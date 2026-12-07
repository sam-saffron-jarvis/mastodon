# frozen_string_literal: true

module NativeTimeline
  class Home
    include Redisable

    EMPTY = [].freeze

    attr_reader :statuses

    def initialize(viewer_id, limit, max_id)
      @viewer_id = viewer_id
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
      payload = statuses.map { |status| @page.render(status) }
      ActiveSupport::JSON.encode(payload, escape: false)
    end

    private

    def feed_ids
      key = FeedManager.instance.key(:home, @viewer_id)
      max = @max_id.present? ? @max_id.to_i : '+inf'
      redis.zrevrangebyscore(key, "(#{max}", '(-inf', limit: [0, @limit], with_scores: true).map { |id, _score| id.to_i }
    end

    def load_page(db, ids)
      page = NativeTimelineQueries::Page.call(db, ids: ids, limit: @limit)
      return true if page.empty?

      @page = StatusPage.new(@viewer_id)
      return false unless @page.load(db, page)

      @statuses = @page.statuses
      true
    end
  end
end
