# frozen_string_literal: true

# Only replaces the cold SQL source reads. AccountSuggestions still owns the
# cache fill, source merging, shuffle and page selection.
module NativeSuggestionRanking
  Queries = NativeSuggestionQueries
  FALLBACK = :native_suggestion_ranking_fallback
  private_constant :FALLBACK

  module_function

  def load(account_id, limit:)
    return unless supported?

    catch(FALLBACK) do
      # Keep the exclusion cache fills at their original source checkpoints.
      featured = featured(account_id, limit)
      friends = read(Account) { |db| Queries::FriendsOfFriends.call(db, account_id:, limit: limit + 1) }
      throw FALLBACK if ambiguous_order?(friends) { |row| [row.frequency, row.followers_count] }

      # Stock still reads these before checking for Elasticsearch, even when
      # it is disabled. Enabled searches stay entirely on the stock ranker.
      read(Follow) { |db| Queries::RecentFollows.call(db, account_id:) }
      global_ids, global_domains = exclusions(account_id)
      locale = I18n.locale.to_s.split(/[_-]/).first
      global = read(FollowRecommendation) do |db|
        Queries::Global.call(db, account_id:, excluded_ids: global_ids, excluded_domains: global_domains, locale:, limit: limit + 1)
      end
      throw FALLBACK if ambiguous_order?(global) { |row| [row.locale_order, row.rank] }

      featured.map { |id| [id, :featured] } + friends.first(limit).map { |row| [row.id, :friends_of_friends] } + global.first(limit).map { |row| [row.id, row.reason] }
    end
  end

  def supported?
    return false if Chewy.enabled? || Mastodon::Feature.fasp_enabled?
    return false unless HomeTimelineDatabase.status_creation_reader_available?(Account)

    pool = Account.connection_pool
    [Account, AccountDomainBlock, AccountStat, AccountSummary, Block, Follow, FollowRecommendation,
     FollowRecommendationSuppression, Setting, User].all? do |model|
      model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end
  end
  private_class_method :supported?

  def featured(account_id, limit)
    setting = Setting['bootstrap_timeline_accounts', source: HomeTimelineDatabase]
    return [] if setting.blank?

    handles = catch(:native_suggestions_fallback) { NativeSuggestions.featured_handles(setting) }
    throw FALLBACK unless handles.is_a?(Array)

    usernames, domains = handles.transpose
    excluded_ids, excluded_domains = exclusions(account_id)
    ids = read(Account) { |db| Queries::Featured.call(db, account_id:, usernames:, domains:, excluded_ids:, excluded_domains:, limit: [limit + 1, 2].min) }
    # The unordered stock source can feed the shared shuffle in either order.
    throw FALLBACK if ids.size > 1

    ids
  end
  private_class_method :featured

  def exclusions(account_id)
    ids = Rails.cache.fetch("exclude_account_ids_for:#{account_id}") { read(Block) { |db| Queries::ExcludedIds.call(db, account_id:) } }
    domains = Rails.cache.fetch("exclude_domains_for:#{account_id}") { read(AccountDomainBlock) { |db| Queries::ExcludedDomains.call(db, account_id:) } }
    [ids, domains]
  end
  private_class_method :exclusions

  def ambiguous_order?(rows)
    rows.each_cons(2).any? { |first, second| yield(first) == yield(second) }
  end
  private_class_method :ambiguous_order?

  def read(model, &)
    HomeTimelineDatabase.read_status_creation(model, &) || throw(FALLBACK)
  end
  private_class_method :read
end
