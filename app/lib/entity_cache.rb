# frozen_string_literal: true

class EntityCache
  include Singleton

  MAX_EXPIRATION = 7.days.freeze

  def status(url)
    # Cache the identity, not a graph containing memoized query loaders or
    # an outdated copy of the status visibility.
    key = to_key(:status_id, url)
    fetched_status = nil
    status_id = Rails.cache.fetch(key, expires_in: MAX_EXPIRATION) do
      fetched_status = FetchRemoteStatusService.new.call(url)
      fetched_status&.id
    end
    return unless status_id
    return fetched_status if fetched_status

    status = Status.find_by(id: status_id)
    Rails.cache.delete(key) unless status
    status
  end

  def mention(username, domain)
    Rails.cache.fetch(to_key(:mention, username, domain), expires_in: MAX_EXPIRATION) do
      find_mention(username, domain) unless domain == 'handle.invalid'
    end
  end

  def emoji(shortcodes, domain, source: nil)
    shortcodes = Array(shortcodes)
    return [] if shortcodes.empty?

    cached       = Rails.cache.read_multi(*shortcodes.map { |shortcode| to_key(:emoji, shortcode, domain) })
    uncached_ids = []

    shortcodes.each do |shortcode|
      uncached_ids << shortcode unless cached.key?(to_key(:emoji, shortcode, domain))
    end

    if uncached_ids.empty?
      uncached = {}
    else
      uncached = find_emojis(shortcodes, domain, source || Qsql.source)
      uncached.each_value { |item| Rails.cache.write(to_key(:emoji, item.shortcode, domain), item, expires_in: MAX_EXPIRATION) }
    end

    shortcodes.filter_map { |shortcode| cached[to_key(:emoji, shortcode, domain)] || uncached[shortcode] }
  end

  def to_key(type, *ids)
    "#{type}:#{ids.compact.map(&:downcase).join(':')}"
  end

  private

  def find_mention(username, domain)
    username = username.to_s.downcase
    query = EntityCacheQueries::Mention
    row = Qsql::Rails.with_notification_name('sql.qsql.entity_cache') do
      Qsql.source.with(connection_owner: Account) do |db|
        domain.nil? ? query.variant(:local).call(db, username:) : query.variant(:remote).call(db, username:, domain: domain.downcase)
      end
    end
    Account.instantiate(row.to_h.stringify_keys) if row
  end

  def find_emojis(shortcodes, domain, source)
    # Preserve the full shortcode set on a partially warm cache, and the
    # serialized AR values shared with existing workers.
    query = EntityCacheQueries::Emojis
    rows = Qsql::Rails.with_notification_name('sql.qsql.entity_cache') do
      source.with(connection_owner: CustomEmoji) do |db|
        domain.nil? ? query.variant(:local).call(db, shortcodes:) : query.variant(:remote).call(db, shortcodes:, domain:)
      end
    end
    rows.to_h { |row| [row.shortcode, CustomEmoji.instantiate(row.to_h.stringify_keys)] }
  end
end
