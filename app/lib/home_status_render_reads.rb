# frozen_string_literal: true

# These reads belong to serialization, not feed selection or bearer auth.
module HomeStatusRenderReads
  # Construct only after loading the page, once per render. Neither auth nor
  # the next request may borrow these viewer-specific answers.
  class Page
    def initialize
      @follows = {}
      @preloaded = false
    end

    # Resolve every follow answer this page can ask in one place. Unknown pairs
    # still use the per-render lazy lookup below.
    def preload!(statuses, viewer, everyone_role: false)
      return if @preloaded

      @preloaded = true
      viewer_id = HomeStatusRenderReads.viewer_account_id(viewer)
      return unless viewer_id

      accounts = HomeStatusRenderReads.rendered_accounts(statuses)
      pairs = HomeStatusRenderReads.follow_pairs(statuses, accounts, viewer_id)
      load_role = everyone_role && HomeStatusRenderReads.everyone_role_needed?(HomeStatusRenderReads.page_accounts(statuses))
      return if pairs.empty? && !load_role

      HomeStatusRenderReads.with(connection_owner: ApplicationRecord) do |db|
        if pairs.any? && load_role
          reads = db.pipeline do |batch|
            [batch.call(HomeStatusRenderReadsQueries::Follows, **HomeStatusRenderReads.follow_binds(pairs)),
             batch.call(NativeApiAuthQueries::FindEveryone, id: UserRole::EVERYONE_ROLE_ID)]
          end
          finish_follows(reads[0].value, pairs)
          finish_role(reads[1].value)
        elsif pairs.any?
          finish_follows(HomeStatusRenderReadsQueries::Follows.call(db, **HomeStatusRenderReads.follow_binds(pairs)), pairs)
        else
          finish_role(NativeApiAuthQueries::FindEveryone.call(db, id: UserRole::EVERYONE_ROLE_ID))
        end
      end
    end

    def following?(account, other_account, &fallback)
      key = [HomeStatusRenderReads.persisted_id(account), HomeStatusRenderReads.persisted_id(other_account)]
      return fallback.call unless key.all?
      @follows.fetch(key) { @follows[key] = HomeStatusRenderReads.following?(account, other_account, &fallback) }
    end

    def everyone_role
      @everyone_role ||= HomeStatusRenderReads.everyone_role
    end

    def with(...)
      HomeStatusRenderReads.with(...)
    end

    private

    def finish_follows(rows, pairs)
      rows.each { |row| @follows[[row.account_id, row.target_account_id]] = true }
      pairs.each { |pair| @follows[pair] = false unless @follows.key?(pair) }
    end

    def finish_role(row)
      @everyone_role = UserRole.instantiate(row.to_h.stringify_keys) if row
    end
  end

  # A projected author contributes its database ID rather than a mutable
  # Account. Never memoize draft or multi-target lookups on this page.
  def self.persisted_id(value)
    return value if value.is_a?(Integer)

    value.id if value.is_a?(Account) && value.persisted?
  end

  def self.viewer_account_id(viewer)
    return viewer.id if viewer.is_a?(Account) && viewer.persisted?
    return viewer.account_id if viewer.respond_to?(:account_id)

    persisted_id(viewer)
  end

  # Accounts the ordinary REST expansion will actually render from this page:
  # each top-level or boosted author and each accepted quote target author.
  def self.rendered_accounts(statuses)
    accounts = page_accounts(statuses)
    statuses.compact.each do |status|
      quote = status.proper&.quote
      next unless quote&.accepted?

      target = quote.quoted_status
      accounts << target.account if target
    end
    accounts
  end

  def self.page_accounts(statuses)
    accounts = []
    statuses.compact.each do |status|
      accounts << status.account
      accounts << status.reblog.account if status.reblog? && status.reblog
      proper = status.proper
      accounts << proper.account if proper && !proper.equal?(status)
    end
    accounts.compact
  end

  def self.follow_pairs(statuses, accounts, viewer_id)
    pairs = {}
    accounts.each do |account|
      author_id = rendered_account_id(account)
      next unless author_id

      feature_follow_directions(account, author_id, viewer_id).each { |pair| pairs[pair] = true }
    end
    statuses.compact.each do |status|
      proper = status.proper
      next unless proper

      quote_follow_directions(proper, viewer_id).each { |pair| pairs[pair] = true }
      quote = proper.quote
      target = quote.quoted_status if quote&.accepted?
      quote_follow_directions(target, viewer_id).each { |pair| pairs[pair] = true } if target
    end
    pairs.keys
  end

  def self.follow_binds(pairs)
    { account_ids: pairs.map(&:first), target_account_ids: pairs.map(&:last) }
  end

  def self.rendered_account_id(account)
    return persisted_id(account) if account.is_a?(Account) || account.is_a?(Integer)

    account.id if account.respond_to?(:id) && account.id.is_a?(Integer)
  end

  def self.feature_follow_directions(account, author_id, viewer_id)
    return [] if author_id == viewer_id
    return [] unless account.respond_to?(:feature_approval_policy)

    if account.local?
      return [] unless account.discoverable? && account.locked?

      [[viewer_id, author_id]]
    else
      return [] if account.feature_approval_policy.to_i.zero?

      policy = InteractionPolicy.new(account.feature_approval_policy.to_i)
      return [] if policy.automatic.public?

      follow_directions(policy, author_id, viewer_id)
    end
  end

  def self.quote_follow_directions(status, viewer_id)
    author_id = rendered_account_id(status.account)
    return [] if author_id.nil? || author_id == viewer_id
    return [] if status.visibility == 'direct' || status.reblog?

    policy = InteractionPolicy.new((status.quote_approval_policy || 0).to_i)
    return [] if policy.automatic.public?

    follow_directions(policy, author_id, viewer_id)
  end

  def self.follow_directions(policy, author_id, viewer_id)
    automatic = policy.automatic
    manual = policy.manual
    directions = []
    if automatic.followers? || (!manual.public? && manual.followers? && !automatic.followers?)
      directions << [viewer_id, author_id]
    end
    if automatic.following? || (!manual.public? && manual.following? && !automatic.following?)
      directions << [author_id, viewer_id]
    end
    directions
  end

  def self.everyone_role_needed?(accounts)
    accounts.any? do |account|
      next false unless account.local? && !account.unavailable?

      user = account_user(account)
      user && user.role_id.nil?
    end
  end

  def self.account_user(account)
    if account.is_a?(Account)
      account.user if account.preloaded?(:user)
    elsif account.respond_to?(:user)
      account.user
    end
  end

  def self.following?(account, other_account)
    account_id = persisted_id(account)
    target_account_id = persisted_id(other_account)
    return yield unless account_id && target_account_id

    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      HomeStatusPageQueries::Follows.call(db, account_id:, target_account_id:) || false
    end
  end

  def self.everyone_role
    row = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NativeApiAuthQueries::FindEveryone.call(db, id: UserRole::EVERYONE_ROLE_ID)
    end
    if row
      UserRole.instantiate(row.to_h.stringify_keys)
    else
      UserRole.create_everyone!
    end
  end

  def self.with(connection_owner:)
    Qsql.source.with(connection_owner: ApplicationRecord) { |db| yield db }
  end
end
