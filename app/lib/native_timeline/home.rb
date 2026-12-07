# frozen_string_literal: true

module NativeTimeline
  class Home < StatusPage
    include Redisable

    def initialize(viewer_id, limit, max_id, content_cache: nil, pipelined: true)
      super(viewer_id, content_cache:, pipelined:)
      @limit = limit
      @max_id = max_id
    end

    # Returns false only for a shape we intentionally leave to the stock renderer.
    def load
      ids = feed_ids
      @statuses = EMPTY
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
      max = @max_id.present? ? @max_id.to_i : '+inf'
      redis.zrevrangebyscore(key, "(#{max}", '(-inf', limit: [0, @limit], with_scores: true).map { |id, _score| id.to_i }
    end

    def load_page(db, ids)
      page_result, filter_results = QueryBatch.run(db, pipelined: @pipelined) do |batch|
        [batch.call(NativeTimelineQueries::Page, ids: ids, limit: @limit), Relationships.enqueue_filters(batch, @viewer_id)]
      end
      page = page_result.value
      return true if page.empty?

      load_statuses(db, page, filter_results:)
    end
  end
end
