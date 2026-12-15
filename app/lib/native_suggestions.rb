# frozen_string_literal: true

module NativeSuggestions
  Queries = NativeSuggestionQueries

  module_function

  def load(account_id, limit:)
    catch(:native_suggestions_fallback) do
      Qsql.with do |db|
        # Cache IDs and source arrays, not accounts or their renderings. All the
        # stock invalidators and the 15-minute lifetime continue to apply.
        recommendations = Rails.cache.fetch("follow_recommendations/#{account_id}", expires_in: 15.minutes) do
          throw :native_suggestions_fallback, :elasticsearch if Chewy.enabled?

          rank(db, account_id)
        end
        hydrate(db, recommendations.first(limit))
      end
    end
  end

  def rank(db, account_id)
    settings, excluded_ids, excluded_domains = source_context(db, account_id)
    handles = featured_handles(settings)
    source_limit = AccountSuggestions::BATCH_SIZE
    eligible = { account_id:, excluded_ids:, excluded_domains:, limit: source_limit + 1 }
    featured, friends, global = db.pipeline do |batch|
      featured = if handles.any?
                   usernames, domains = handles.transpose
                   batch.call(Queries::Featured, **eligible, usernames:, domains:)
                 end
      [featured, batch.call(Queries::FriendsOfFriends, account_id:, limit: source_limit + 1),
       batch.call(Queries::Global, **eligible, locale: I18n.locale.to_s.split(/[_-]/).first)]
    end

    featured_ids = featured ? featured.value : []
    friend_rows = friends.value
    global_rows = global.value
    # Do not seed the shared cache with an arbitrary choice when an unordered
    # source or an unresolved ranking tie straddles the stock source limit.
    if featured_ids.size > source_limit ||
       tied_at_limit?(friend_rows, source_limit) { |row| [row.frequency, row.followers_count] } ||
       tied_at_limit?(global_rows, source_limit) { |row| [row.locale_order, row.rank] }
      throw :native_suggestions_fallback, :ambiguous_rank_cutoff
    end

    by_id = {}
    featured_ids.each { |id| (by_id[id] ||= []) << :featured }
    friend_rows.first(source_limit).each { |row| (by_id[row.id] ||= []) << :friends_of_friends }
    global_rows.first(source_limit).each { |row| (by_id[row.id] ||= []).concat(row.reason.map(&:to_sym)) }
    by_id.to_a.shuffle
  end

  def source_context(db, account_id)
    keys = [Setting.cache_key('bootstrap_timeline_accounts'), "exclude_account_ids_for:#{account_id}", "exclude_domains_for:#{account_id}"]
    cached = Rails.cache.read_multi(*keys)
    return cached.values_at(*keys) if cached.size == keys.size

    settings, ids, domains = db.pipeline do |batch|
      [(batch.call(Queries::BootstrapSetting) unless cached.key?(keys[0])),
       (batch.call(Queries::ExcludedIds, account_id:) unless cached.key?(keys[1])),
       (batch.call(Queries::ExcludedDomains, account_id:) unless cached.key?(keys[2]))]
    end
    misses = [-> { settings_value(settings.value) }, -> { ids.value }, -> { domains.value }]
    keys.zip(misses).map do |key, load|
      cached.fetch(key) { Rails.cache.fetch(key) { load.call } }
    end
  end

  def settings_value(row)
    return Setting.default_settings['bootstrap_timeline_accounts'] unless row

    attributes = row.attributes
    Setting.decode_value(attributes['value'] || attributes[:value])
  end

  def featured_handles(setting)
    return [] if setting.blank?
    throw :native_suggestions_fallback, :unsupported_settings unless setting.is_a?(String)

    handles = setting.split(',').filter_map do |entry|
      username, domain = entry.strip.sub(/\A@/, '').split('@', 2)
      next if username.blank?

      [username.downcase, (domain.downcase unless TagManager.instance.local_domain?(domain))]
    end
    throw :native_suggestions_fallback, :unsupported_settings if handles.empty?

    handles
  end

  def tied_at_limit?(rows, limit)
    rows.size > limit && yield(rows[limit - 1]) == yield(rows[limit])
  end

  def hydrate(db, recommendations)
    return [] if recommendations.empty?

    ids = recommendations.map(&:first)
    rows, users = db.pipeline do |batch|
      [batch.call(Queries::Accounts, ids:), batch.call(Queries::Users, ids:)]
    end
    users_by_account = users.value.index_by(&:account_id)
    throw :native_suggestions_fallback, :ambiguous_users if users_by_account.size != users.value.size

    accounts = rows.value.to_h do |row|
      account = Account.instantiate(row.account_attributes)
      user = users_by_account[row.id]
      stat = AccountStat.instantiate(row.stat_attributes) if row.stat_attributes
      account.association(:account_stat).target = stat
      account.association(:user).target = user && User.instantiate(user.attributes)
      [row.id, account]
    end
    recommendations.filter_map do |id, sources|
      account = accounts[id]
      AccountSuggestions::Suggestion.new(account:, sources:) if account
    end
  end
end
