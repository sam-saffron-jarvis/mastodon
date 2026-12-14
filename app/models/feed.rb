# frozen_string_literal: true

class Feed
  include Redisable

  def initialize(type, id, options = {})
    @type = type
    @id = id
    @options = options
  end

  def get(limit, max_id = nil, since_id = nil, min_id = nil)
    limit    = limit.to_i
    max_id   = max_id.to_i if max_id.present?
    since_id = since_id.to_i if since_id.present?
    min_id   = min_id.to_i if min_id.present?

    from_redis(limit, max_id, since_id, min_id)
  end

  protected

  def from_redis(limit, max_id, since_id, min_id)
    filters = []
    filters << :exclude_direct if @options[:exclude_direct]
    filters << :exclude_reblogs if @options[:exclude_reblogs]
    filters << :exclude_quotes if @options[:exclude_quotes]
    filters << :exclude_replies if @options[:exclude_replies]

    filters_present = filters.any?
    limit_clause = [0, limit] unless filters_present

    max_id = '+inf' if max_id.blank?
    if min_id.blank?
      since_id = '-inf' if since_id.blank?
      ids = redis.zrevrangebyscore(key, "(#{max_id}", "(#{since_id}", limit: limit_clause, with_scores: true).map { |id| id.first.to_i }
    else
      ids = redis.zrangebyscore(key, "(#{min_id}", "(#{max_id}", limit: limit_clause, with_scores: true).map { |id| id.first.to_i }
    end

    return [] if ids.empty?

    binds = { ids: ids, limit: limit }
    binds[:reply_to_id] = @id if @options[:exclude_replies]
    ascending_filtered = min_id.present? && filters_present
    base = if ascending_filtered
             StatusGraphQueries::FeedStatusesAscending
           else
             StatusGraphQueries::FeedStatuses
           end
    query = filters.empty? ? base : base.variant(*filters)
    rows = Status.read { |db| query.call(db, **binds) }.map { |row| Status.instantiate(row.to_h.stringify_keys) }
    ascending_filtered ? rows.reverse : rows
  end

  def key
    FeedManager.instance.key(@type, @id)
  end
end
