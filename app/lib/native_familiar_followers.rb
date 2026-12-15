# frozen_string_literal: true

module NativeFamiliarFollowers
  Queries = NativeFamiliarFollowerQueries
  PATH = '/api/v1/accounts/familiar_followers'
  SCALAR_QUERY = /\Aid=[1-9][0-9]{0,18}\z/
  MAX_QUERY = 'id=9223372036854775807'

  module_function

  def scalar_request?(request)
    return false unless request.path_info == PATH && request.get? && request.script_name.empty?

    query = request.query_string
    return false unless query.bytesize <= MAX_QUERY.bytesize && query.ascii_only? && SCALAR_QUERY.match?(query)
    return false if query.bytesize == MAX_QUERY.bytesize && query > MAX_QUERY

    target = "#{PATH}?#{query}"
    original = request.get_header('ORIGINAL_FULLPATH')
    uri = request.get_header('REQUEST_URI')
    return false unless (uri || original) == target && (original.nil? || original == target)
    return false unless NativeApiAuth.canonical_read_bearer?(request)
    return true unless request.respond_to?(:request_parameters)

    request.request_parameters.empty? && request.query_parameters == { 'id' => query.delete_prefix('id=') }
  end

  def direct_connection?
    return false if DatabaseHelper.replica_enabled?
    models = [Account, AccountStat, Follow, User, UserRole, WebauthnCredential, Doorkeeper::AccessToken]
    return false if models.any? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }

    if Mastodon::QsqlRuntime.ar_free?
      Mastodon::QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open?
    else
      NativeApiAuth.account_show_connection? && HomeTimelineDatabase.status_creation_reader_available?(ApplicationRecord)
    end
  end

  def load_scalar(id, viewer_id)
    HomeTimelineDatabase.read_status_creation(ApplicationRecord) do |db|
      targets = Queries::Target.call(db, id:)
      next [] if targets.empty?

      target = targets.first
      ids = target.hide_collections ? [] : Queries::TargetFollows.call(db, id:, viewer_id:).map(&:account_id)
      # The stock Follow relation supplies the order, not the account preload.
      rows = ids.empty? ? {} : HomeStatusPageQueries::Authors.call(db, ids: ids.uniq)
      next :missing_follower unless ids.all? { |follower_id| rows.key?(follower_id) }

      accounts = ids.map { |follower_id| build_profile(rows.fetch(follower_id)) }
      next :unsupported_profile if accounts.any? { |account| !supported_profile?(account) }

      [FamiliarFollowersPresenter::Result.new(id: target.id, accounts:)]
    end || :unavailable_read
  end

  def build_profile(row)
    account = NativeApiAuth.instantiate(Account, row.attributes)
    NativeApiAuth.preload(account, :account_stat, NativeApiAuth.instantiate(AccountStat, row.stats))
    user = NativeApiAuth.instantiate(User, row.owner)
    NativeApiAuth.preload(account, :user, user)
    NativeApiAuth.preload(user, :role, NativeApiAuth.instantiate(UserRole, row.role)) if user
    account
  end
  private_class_method :build_profile

  def supported_profile?(account)
    return false unless account.association(:account_stat).target
    return true if account.unavailable?

    # Leave nested moves and mention-cache fills to the stock renderer. The
    # latter uses the Rails connection even though the lookup itself is typed.
    return false if account.moved?
    return true unless account.local?

    [account.note, *account.fields.map(&:value)].none? { |text| text&.include?('@') }
  end
  private_class_method :supported_profile?

  def load(ids, viewer_id)
    return [] if ids.empty?

    Qsql.with do |db|
      targets, follows = read_graph(db, ids, viewer_id)
      visible = targets.reject(&:hide_collections).to_set(&:id)
      follows = follows.select { |follow| visible.include?(follow.target_account_id) }
      followers = load_followers(db, follows.map(&:account_id).uniq)
      next :missing_follower if followers.nil?

      follows_by_target = follows.group_by(&:target_account_id)
      targets.map do |target|
        accounts = (follows_by_target[target.id] || []).map { |follow| followers.fetch(follow.account_id) }
        FamiliarFollowersPresenter::Result.new(id: target.id, accounts:)
      end
    end
  end

  def read_graph(db, ids, viewer_id)
    if ids.one?
      # With one target the follow membership test doesn't depend on its row.
      targets, follows = db.pipeline do |batch|
        [batch.call(Queries::Target, id: ids.first),
         batch.call(Queries::TargetFollows, id: ids.first, viewer_id:)]
      end
      return [targets.value, follows.value]
    end

    targets = Queries::Targets.call(db, ids:)
    follows = case targets.size
              when 0 then []
              when 1 then Queries::TargetFollows.call(db, id: targets.first.id, viewer_id:)
              else Queries::Follows.call(db, ids: targets.map(&:id), viewer_id:)
              end
    [targets, follows]
  end

  def load_followers(db, ids)
    return {} if ids.empty?

    rows = Queries::Followers.call(db, ids:)
    return unless rows.size == ids.size

    rows.transform_values do |row|
      Account.instantiate(row.account_attributes).tap do |account|
        stat = AccountStat.instantiate(row.stat_attributes) if row.stat_attributes
        account.association(:account_stat).target = stat
      end
    end
  end
end
