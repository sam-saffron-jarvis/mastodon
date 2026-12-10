# frozen_string_literal: true

# The ordinary HomeFeed's bounded Redis window and qsql status page reads.
module HomeStatusPage
  SIGNED_BIGINT = (-(1 << 63)...(1 << 63)).freeze
  private_constant :SIGNED_BIGINT

  Selection = Data.define(:ids, :account_id, :limit, :filters, :oldest_window, :read_required) do
    def read_required? = read_required

    def load(db)
      return [] unless read_required?

      query = oldest_window ? HomeStatusPageQueries::OldestWindow : HomeStatusPageQueries::Newest
      query.call(db, ids:, account_id:, limit:, **filters)
    end
  end

  def self.preload(statuses, render_media: false)
    return statuses if statuses.empty?

    attach_related_statuses(statuses)
    preload_payloads(statuses + statuses.filter_map(&:reblog), statuses.filter_map(&:thread), render_media:)
    statuses
  end

  # The stock serializer gets these accounts on the rendering connection:
  # quoted_account supplies relationship keys; the status's account is used
  # for policy and URLs. These need not be the same account. When the page
  # came from a replica, the attachment associations also belong here.
  def self.preload_render_quote_accounts(statuses, render_media: false)
    if render_media && DatabaseHelper.replica_enabled?
      media = statuses.flat_map do |status|
        reblog = status.association(:reblog)
        loaded_media(status) + (reblog.loaded? && reblog.target ? loaded_media(reblog.target) : [])
      end
      preload_missing_media_associations(media)
    end

    quotes = statuses.filter_map { |status| status.proper&.quote }
    return if quotes.empty?

    local_or_accepted = quotes.select { |quote| quote.accepted? || quote.status.local? }
    targets = local_or_accepted.filter_map(&:quoted_status)
    ids = (quotes.filter_map(&:quoted_account_id) + targets.map(&:account_id)).uniq
    return if ids.empty?

    authors = HomeTimelineDatabase.with { |db| load_authors(db, ids) }
    targets.each { |status| status.association(:account).target = authors[status.account_id] }
    quotes.each { |quote| quote.association(:quoted_account).target = authors[quote.quoted_account_id] }
  end

  def self.preload_render_quote_status(status, render_media: false)
    if status.association(:status_stat).loaded?
      preload_missing_media_associations(loaded_media(status)) if render_media && DatabaseHelper.replica_enabled?
    else
      preload_payloads([status], [], nested_quotes: true, render_media:)
    end
  end

  def self.preload_singleton(status, &supported)
    preload_payloads([status], [], render_media: true, &supported)
  end

  def self.preload_payloads(occurrences, related, render_media:, nested_quotes: false)
    selected = occurrences.uniq(&:id)
    media = []
    preload_source = block_given? ? method(:read_singleton) : HomeTimelineDatabase.method(:with)
    loaded = preload_source.call do |db|
      payloads = HomeStatusPageQueries::Payloads.call(db, ids: selected.map(&:id), poll_ids: selected.map(&:poll_id),
                                                         conversation_ids: selected.map(&:conversation_id), application_ids: selected.map(&:application_id), render_media:)
      next false if block_given? && !yield(payloads.fetch(selected.first.id))

      occurrences.each do |status|
        row = payloads.fetch(status.id)
        attachments = attach_payload(status, row)
        attachments.each { |attachment| media << [attachment, status, row.media_status_kept] } if render_media
      end
      typed_media = !media.empty? && !DatabaseHelper.replica_enabled? && stock_media_scope?(Status) && stock_media_scope?(Account)
      cards = occurrences.filter_map { |status| status.preview_cards_status&.preview_card }
      author_targets = occurrences + related + occurrences.flat_map(&:active_mentions)
      if nested_quotes
        quotes = occurrences.filter_map(&:quote)
        quote_targets = fetch_related(db, quotes.filter_map(&:quoted_status_id).uniq)
        quotes.each { |quote| quote.association(:quoted_status).target = quote_targets[quote.quoted_status_id] }
        author_targets.concat(quote_targets.values).reject! { |record| record.association(:account).loaded? }
      end
      author_ids = author_targets.map(&:account_id) + cards.map(&:author_account_id)
      author_ids.concat(media.filter_map { |attachment,| attachment.account_id if pending_media_target?(attachment.association(:account)) }) if typed_media
      authors = load_authors(db, author_ids.compact.uniq)
      author_targets.each { |record| record.association(:account).target = authors[record.account_id] }
      cards.each { |card| card.association(:author_account).target = authors[card.author_account_id] }
      attach_media_targets(media, authors) if typed_media
      true
    end
    return false unless loaded

    # Home can select media on the replica, but lazy status/owner reads used
    # to happen on the rendering connection. Do not cache replica targets.
    if !media.empty? && (nested_quotes || !DatabaseHelper.replica_enabled?)
      preload_missing_media_associations(media.map(&:first))
    end
    # Other polymorphic targets still use their model's association scope.
    tagged_objects = occurrences.flat_map(&:tagged_objects).reject { |tagged| tagged.association(:object).loaded? }
    ActiveRecord::Associations::Preloader.new(records: tagged_objects, associations: :object).call unless tagged_objects.empty?
    true
  end
  private_class_method :preload_payloads

  def self.read_singleton(&)
    HomeTimelineDatabase.read_status_creation(Status, &)
  end
  private_class_method :read_singleton

  def self.attach_media_targets(media, authors)
    media.each do |attachment, status, kept|
      owner = attachment.association(:account)
      owner.target = authors[attachment.account_id] if pending_media_target?(owner)

      parent = attachment.association(:status)
      next unless pending_media_target?(parent)

      # A status selected earlier is not proof that it is still kept. Only
      # reuse it when the payload read confirmed the association's row.
      if attachment.status_id.nil?
        parent.target = nil
      elsif attachment.status_id == status.id
        if kept == false
          parent.target = nil
        elsif kept && status.persisted? && !status.discarded?
          parent.target = status
        end
      end
    end
  end
  private_class_method :attach_media_targets

  def self.loaded_media(status)
    association = status.association(:media_attachments)
    association.loaded? ? association.target : []
  end
  private_class_method :loaded_media

  def self.pending_media_target?(association)
    !association.loaded? || association.stale_target?
  end
  private_class_method :pending_media_target?

  def self.stock_media_scope?(model)
    return false if model.current_scope || model.global_current_scope

    values = model.scope_for_association.values
    model == Status ? values == Status.unscoped.recent.kept.values : values.empty?
  end
  private_class_method :stock_media_scope?

  def self.preload_missing_media_associations(attachments)
    return if attachments.empty?

    { status: Status, account: Account }.each do |name, model|
      pending = attachments.filter_map do |attachment|
        association = attachment.association(name)
        association if pending_media_target?(association)
      end
      next if pending.empty?

      if stock_media_scope?(model)
        pending.each(&:reset)
        ActiveRecord::Associations::Preloader.new(records: pending.map(&:owner), associations: name).call
      else
        preload_scoped_media_targets(model, pending)
      end
    end
  end
  private_class_method :preload_missing_media_associations

  def self.preload_scoped_media_targets(model, pending)
    groups = pending.group_by { |association| association.owner[association.reflection.foreign_key] }
    groups.delete(nil)&.each { |association| association.target = nil }
    return if groups.empty?

    # Use the exact belongs-to scope, including global scopes and any
    # per-owner limit/offset, in one read for this association.
    grouped = groups.values
    sql = grouped.each_with_index.map do |associations, index|
      association = associations.first
      association.reset_scope
      scope = association.scope
      scope = scope.limit(1) unless scope.limit_value == 0
      "SELECT #{index} AS home_media_owner_index, target.* FROM (#{scope.to_sql}) target"
    end.join(' UNION ALL ')
    records = model.find_by_sql(sql).index_by { |record| record[:home_media_owner_index] }
    grouped.each_with_index { |associations, index| associations.each { |association| association.target = records[index] } }
  end
  private_class_method :preload_scoped_media_targets

  # The reader only needs these fields if keyword filters read searchable
  # text. Other quote payloads remain owned by the rendering connection.
  def self.preload_filter_inputs(statuses)
    targets = statuses.reject { |status| status.reblog? || (status.association(:media_attachments).loaded? && status.association(:preloadable_poll).loaded?) }
    return if targets.empty?

    rows = HomeTimelineDatabase.with do |db|
      HomeStatusPageQueries::QuoteFilterPayloads.call(db, ids: targets.map(&:id), poll_ids: targets.map(&:poll_id))
    end
    targets.each do |status|
      row = rows.fetch(status.id)
      poll = status.association(:preloadable_poll)
      poll.target = row.poll && Poll.instantiate(row.poll) unless poll.loaded?
      media = status.association(:media_attachments)
      media.target = row.attachments ? row.attachments.map { |data| MediaAttachment.instantiate(data) } : [] unless media.loaded?
    end
  end

  def self.preload_quote_targets(statuses)
    quotes = statuses.filter_map { |status| status.proper&.quote }
    ids = quotes.filter_map(&:quoted_status_id).uniq
    related = load_related(ids)
    quotes.each { |quote| quote.association(:quoted_status).target = related[quote.quoted_status_id] }
    statuses
  end

  def self.attach_related_statuses(statuses)
    ids = statuses.flat_map { |status| [status.in_reply_to_id, status.reblog_of_id] }.compact.uniq
    related = load_related(ids)
    statuses.each do |status|
      status.association(:thread).target = related[status.in_reply_to_id]
      status.association(:reblog).target = related[status.reblog_of_id]
    end
  end
  private_class_method :attach_related_statuses

  def self.load_related(ids)
    return {} if ids.empty?

    HomeTimelineDatabase.with { |db| fetch_related(db, ids) }
  end

  def self.fetch_related(db, ids)
    rows = HomeStatusPageQueries::Related.call(db, ids:)
    projector = HomeStatusPageQueries::RelatedStatuses
    return projector.transform_values!(rows) if rows.empty? || projector.prepared?

    rows.transform_values! { |row| Status.instantiate(row.to_h.stringify_keys) }
  end
  private_class_method :fetch_related

  def self.load_authors(db, ids)
    HomeStatusPageQueries::Authors.call(db, ids:).transform_values! { |row| build_author(row) }
  end

  def self.build_author(row)
    account = Account.instantiate(row.attributes)
    account.association(:account_stat).target = row.stats && AccountStat.instantiate(row.stats)
    user = row.owner && User.instantiate(row.owner)
    account.association(:user).target = user
    if user
      user.association(:account).target = account
      user.association(:role).target = row.role && UserRole.instantiate(row.role)
    end
    account
  end
  private_class_method :build_author

  def self.attach_payload(status, row)
    quote = row.quote && Quote.instantiate(row.quote)
    quote.association(:status).target = status if quote
    status.association(:quote).target = quote
    status.association(:active_mentions).target = row.mentions ? row.mentions.map { |data| Mention.instantiate(data) } : []
    status.association(:status_stat).target = row
    status.association(:application).target = row.application && Doorkeeper::Application.instantiate(row.application)
    status.association(:conversation).target = row.conversation && Conversation.instantiate(row.conversation)
    poll = status.association(:preloadable_poll)
    poll.target = row.poll && Poll.instantiate(row.poll) unless poll.loaded?
    media = status.association(:media_attachments)
    media.target = row.attachments ? row.attachments.map { |data| MediaAttachment.instantiate(data) } : [] unless media.loaded?
    status.association(:tags).target = row.tags ? row.tags.map { |data| Tag.instantiate(data) } : []
    status.association(:tagged_objects).target = row.tagged_objects ? row.tagged_objects.map { |data| build_tagged_object(status, data) } : []
    card_link = row.card_link && PreviewCardsStatus.instantiate(row.card_link)
    card_link.association(:preview_card).target = row.card && PreviewCard.instantiate(row.card) if card_link
    status.association(:preview_cards_status).target = card_link
    media.target
  end
  private_class_method :attach_payload

  def self.build_tagged_object(status, data)
    tagged = TaggedObject.instantiate(data.except('collection'))
    tagged.association(:status).target = status
    if tagged.object_type == 'Collection'
      attributes = data['collection']
      tagged.association(:object).target = attributes && Collection.instantiate(attributes)
    end
    tagged
  end
  private_class_method :build_tagged_object

  def self.select_candidates(redis:, account_id:, limit:, max_id:, since_id:, min_id:, filters:)
    max_id = max_id.presence&.to_i
    since_id = since_id.presence&.to_i
    min_id = min_id.presence&.to_i
    flags = {
      exclude_direct: !!filters[:exclude_direct],
      exclude_reblogs: !!filters[:exclude_reblogs],
      exclude_quotes: !!filters[:exclude_quotes],
      exclude_replies: !!filters[:exclude_replies],
    }
    filtered = flags.value?(true)
    redis_limit = [0, limit] unless filtered
    key = FeedManager.instance.key(:home, account_id)
    high = "(#{max_id || '+inf'}"
    members = if min_id.nil?
                redis.zrevrangebyscore(key, high, "(#{since_id || '-inf'}", limit: redis_limit, with_scores: true)
              else
                redis.zrangebyscore(key, "(#{min_id}", high, limit: redis_limit, with_scores: true)
              end

    # The member (not its score) is the ID. A duplicate/coercion miss consumes
    # any Redis window slot it occupied, so only drop overflow after selection.
    ids = members.filter_map do |member, _score|
      id = member.to_i
      id if SIGNED_BIGINT.cover?(id)
    end
    oldest_window = !min_id.nil? && filtered
    # Stock skips an empty reverse predicate (including Redis LIMIT 0) and
    # a lone unbindable ID. A multi-member IN is still a real kept-row read
    # after ID normalization, even if no bigint survives. The filtered forward
    # path always executes its outer SELECT. A SQL LIMIT 0 suppresses rows,
    # not the bounded read or an error on the selected connection.
    read_required = oldest_window || members.length > 1 || !ids.empty?
    Selection.new(ids:, account_id:, limit:, filters: flags, oldest_window:, read_required:)
  end
end
