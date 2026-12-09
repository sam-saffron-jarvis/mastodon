# frozen_string_literal: true

module NativeTimeline
  class Home < StatusPage
    include Redisable

    def initialize(viewer_id, limit, max_id: nil, since_id: nil, min_id: nil, filters: EMPTY, content_cache: nil, pipelined: true)
      super(viewer_id, content_cache:, pipelined:)
      @limit = limit
      @max_id = max_id.presence&.to_i
      @since_id = since_id.presence&.to_i
      @min_id = min_id.presence&.to_i
      @filters = filters
    end

    # Returns false only for a shape we intentionally leave to the stock renderer.
    def load
      @statuses = EMPTY
      return true if @limit.zero?

      ids = feed_ids
      return true if ids.empty?

      Qsql.with { |db| load_page(db, ids) }
    end

    def json
      return '[]' if statuses.empty?

      # Rails passes escape: false to the stock serializer for an application/json response.
      payload = statuses.map { |status| render(status) }
      ActiveSupport::JSON.encode(payload, escape: false)
    end

    private

    def feed_ids
      key = FeedManager.instance.key(:home, @viewer_id)
      max = "(#{@max_id || '+inf'}"
      # Filters run in SQL, so only unfiltered pages can limit Redis candidates.
      redis_limit = [0, @limit] if @filters.empty?
      ids = if @min_id
              redis.zrangebyscore(key, "(#{@min_id}", max, limit: redis_limit)
            else
              redis.zrevrangebyscore(key, max, "(#{@since_id || '-inf'}", limit: redis_limit)
            end
      ids.map!(&:to_i)
    end

    def ascending_page?
      @min_id && !@filters.empty?
    end

    def page_query(query, ids)
      parts = ascending_page? ? @filters : [:descending, *@filters]
      binds = { ids:, limit: @limit }
      binds[:viewer_id] = @viewer_id if @filters.include?(:exclude_replies)
      [query.variant(*parts), binds]
    end

    def load_page(db, ids)
      query, binds = page_query(NativeTimelineQueries::Page, ids)
      page_result, filter_results = QueryBatch.run(db, pipelined: @pipelined) do |batch|
        [batch.call(query, **binds), Relationships.enqueue_filters(batch, @viewer_id)]
      end
      page = page_result.value
      return true if page.empty?

      # Stock selects the oldest survivors for a filtered min_id page, but
      # always serializes the selected rows in descending status ID order.
      load_statuses(db, ascending_page? ? page.reverse : page, filter_results:)
    end
  end
end
