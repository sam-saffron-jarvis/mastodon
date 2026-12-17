# frozen_string_literal: true

class Feed
  include Redisable

  def initialize(type, id, options = {})
    @type = type
    @id = id
    @options = options
  end

  def kept_rows(limit, max_id = nil, since_id = nil, min_id = nil)
    selection = HomeStatusPage.select_candidates(redis:, account_id: @id, limit: limit.to_i, max_id:, since_id:, min_id:,
                                                   filters: @options, feed_type: @type)
    return [] unless selection.read_required?

    HomeTimelineDatabase.with { |db| selection.load(db) }
  end
end
