# frozen_string_literal: true

module FilterCache
  extend Redisable

  ACTIONS = { 0 => 'warn', 1 => 'hide', 2 => 'blur' }.freeze
  ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  def self.for_account(account_id, home: false)
    raise ArgumentError unless account_id.is_a?(String) || account_id.is_a?(Integer)

    filters = Rails.cache.fetch("filters:v3:#{account_id}") { load_rules(ID_TYPE.serialize(account_id), Time.now.utc, home:) }
    now = Time.now.utc
    filters.filter_map do |filter, rules|
      next if filter.expired?(now)

      [filter, rules.transform_values { |rule| rule.dup.freeze }.freeze].freeze
    end.freeze
  rescue ActiveModel::RangeError
    []
  end

  def self.load_rules(account_id, now, home:)
    source = home ? HomeTimelineDatabase : Qsql.source
    grouped = source.with(connection_owner: ApplicationRecord) { |db| FilterCacheQueries::Rules.call(db, account_id:, now:) }
    grouped.values.map do |rows|
      filter = CustomFilter.new(rows.first)
      regexps = rows.filter_map { |rule| keyword_regex(rule.keyword, rule.whole_word) unless rule.keyword.nil? }
      status_ids = rows.filter_map(&:status_id)
      rules = {}
      rules[:keywords] = Regexp.union(regexps) unless regexps.empty?
      rules[:status_ids] = status_ids unless status_ids.empty?
      [filter, rules]
    end
  end
  private_class_method :load_rules

  def self.apply(cached_filters, status, &searchable_text)
    cached_filters.filter_map do |filter, rules|
      match = rules[:keywords].match(searchable_text ? searchable_text.call(status.proper) : status.proper.searchable_text) if rules[:keywords]
      keyword_matches = [match.to_s] unless match.nil?
      status_matches = [status.id, status.reblog_of_id].compact & rules[:status_ids] if rules[:status_ids].present?

      next if keyword_matches.blank? && status_matches.blank?

      FilterResultPresenter.new(filter: filter, keyword_matches: keyword_matches, status_matches: status_matches)
    end
  end

  def self.keyword_regex(keyword, whole_word)
    escaped = Regexp.escape(keyword)
    return /#{escaped}/i unless whole_word

    start_boundary = '\b' if /\A[[:word:]]/.match?(keyword)
    end_boundary = '\b' if /[[:word:]]\z/.match?(keyword)
    /(?mix:#{start_boundary}#{escaped}#{end_boundary})/
  end

  def self.invalidate!(account_id)
    # Use the same key and request-local eviction as the stock callback.
    Rails.cache.delete("filters:v3:#{account_id}")
    redis.publish("timeline:#{account_id}", { event: :filters_changed }.to_json)
    redis.publish("timeline:system:#{account_id}", { event: :filters_changed }.to_json)
  end
end
