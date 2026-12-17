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
    attributes = Rails.cache.fetch(to_key(:mention, username, domain), expires_in: MAX_EXPIRATION) do
      find_mention(username, domain) unless domain == 'handle.invalid'
    end
    Account.instantiate(attributes) if attributes
  end

  def emoji(shortcodes, domain, source: nil)
    shortcodes = Array(shortcodes)
    return [] if shortcodes.empty?

    keys = shortcodes.map { |shortcode| to_key(:emoji, shortcode, domain) }
    cached = Rails.cache.read_multi(*keys)
    fresh = {}
    # A partial miss refreshes the entire set for the next request. This
    # response keeps the snapshot it already read for each cache hit.
    unless keys.all? { |key| cached.key?(key) }
      fresh = find_emojis(shortcodes, domain, source)
      fresh.each do |code, attributes|
        Rails.cache.write(to_key(:emoji, code, domain), attributes, expires_in: MAX_EXPIRATION)
      end
    end

    shortcodes.each_with_index.filter_map do |shortcode, index|
      attributes = cached[keys[index]] || fresh[shortcode]
      CustomEmoji.instantiate(attributes) if attributes
    end
  end

  def to_key(type, *ids)
    # Keep plain row hashes separate from older serialized model instances.
    type = "#{type}:row" if type == :emoji || type == :mention
    "#{type}:#{ids.compact.map(&:downcase).join(':')}"
  end

  private

  def find_mention(username, domain)
    username = username.to_s.downcase
    query = EntityCacheQueries::Mention
    row = Qsql::Rails.with_notification_name('sql.qsql.entity_cache') do
      Qsql.source.with do |db|
        domain.nil? ? query.variant(:local).call(db, username:) : query.variant(:remote).call(db, username:, domain: domain.downcase)
      end
    end
    row.to_h.stringify_keys if row
  end

  def find_emojis(shortcodes, domain, source)
    query = EntityCacheQueries::Emojis
    rows = Qsql::Rails.with_notification_name('sql.qsql.entity_cache') do
      read = lambda do |db|
        domain.nil? ? query.variant(:local).call(db, shortcodes:) : query.variant(:remote).call(db, shortcodes:, domain:)
      end
      source ? source.with(connection_owner: CustomEmoji, &read) : Qsql.source.with(&read)
    end
    rows.to_h { |row| [row.shortcode, row.to_h.stringify_keys] }
  end
end
