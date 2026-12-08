# frozen_string_literal: true

module NativeTimeline
  # Same StatusPage renderer as the account and context endpoints, with
  # ordering determined by the endpoint's own keyset rather than status ids.
  class FeedPage
    include Redisable

    Queries = NativeStatusReadQueries

    attr_reader :statuses, :interactions

    def initialize(viewer, limit:, params:)
      @viewer = viewer
      @limit = limit
      @params = params
    end

    def public_feed(topic: false)
      plan = OngoingFeed.new(@viewer, @params, topic:)
      return empty if plan.incompatible?

      Qsql.with do |db|
        binds = plan.binds
        if topic
          tags = topic_tags(db)
          next empty unless tags

          anchor, *remaining = tags.delete(:all_tags)
          ids = if anchor
                  fetch_page(db, Queries::TagPageWithRequired, **binds, **tags, required_tag_id: anchor, remaining_tags: remaining)
                else
                  fetch_page(db, Queries::TagPage, **binds, **tags)
                end
          load(db, ids)
        else
          load(db, fetch_page(db, Queries::PublicPage, **binds, languages: @viewer&.chosen_languages || []))
        end
      end
    end

    def list(list_id)
      Qsql.with do |db|
        # A missing or non-owned list must not touch Redis or render a page.
        next false unless Queries::OwnedList.call(db, id: list_id, viewer_id: @viewer.id)

        key = FeedManager.instance.key(:list, list_id)
        max = @params[:max_id].presence || '+inf'
        min = @params[:min_id].presence
        ids = if min
                redis.zrangebyscore(key, "(#{min.to_i}", "(#{max}", limit: [0, @limit])
              else
                since = @params[:since_id].presence || '-inf'
                redis.zrevrangebyscore(key, "(#{max}", "(#{since}", limit: [0, @limit])
              end.map(&:to_i)
        load(db, ids.sort.reverse, allow_stale_ids: true)
      end
    end

    def interactions_page(bookmark:)
      Qsql.with do |db|
        @interactions = fetch_page(db, Queries::Interactions, viewer_id: @viewer.id, bookmark:)
        load(db, @interactions.map(&:status_id))
      end
    end

    def show(status_id)
      Qsql.with do |db|
        root = NativeStatusContextQueries::Root.call(db, id: status_id, viewer_id: @viewer&.id, viewer_domain: @viewer&.domain)
        next :missing unless root&.allowed

        load(db, [status_id], standalone: true) ? :loaded : :unsupported
      end
    end

    def json(single: false)
      payload = single ? @page.render(statuses.first) : statuses.map { |status| @page.render(status) }
      ActiveSupport::JSON.encode(payload, escape: false)
    end

    private

    def empty
      @statuses = []
      true
    end

    def load(db, ids, allow_stale_ids: false, standalone: false)
      return empty if ids.empty?

      rows = NativeTimelineQueries::Related.call(db, ids: ids).index_by(&:id)
      return false unless allow_stale_ids || rows.size == ids.uniq.size
      return empty if rows.empty?

      @page = StatusPage.new(@viewer&.id, standalone:)
      return false unless @page.load(db, ids.uniq.filter_map { |id| rows[id] })

      @statuses = @page.statuses
      true
    end

    def fetch_page(db, statement, **binds)
      min_id = @params[:min_id].presence
      lower = min_id || @params[:since_id].presence
      parts = min_id ? [] : [:descending]
      if @params[:max_id].present?
        parts << :before
        binds[:before_id] = @params[:max_id].to_i
      end
      if lower
        parts << :after
        binds[:after_id] = lower.to_i
      end
      result = statement.variant(*parts).call(db, **binds, limit: @limit)
      min_id ? result.reverse : result
    end

    def topic_tags(db)
      normalizer = HashtagNormalizer.new
      root = normalizer.normalize(@params.fetch(:id))
      # TagFeed deduplicates the raw request names with the base tag before
      # capping the list. Retain up to one extra in case one is the base tag.
      any = Array(@params[:any]).uniq.take(TagFeed::LIMIT_PER_MODE + 1)
      all = Array(@params[:all]).take(TagFeed::LIMIT_PER_MODE)
      none = Array(@params[:none]).take(TagFeed::LIMIT_PER_MODE)
      names = [root] | (any + all + none).map { |name| normalizer.normalize(name) }
      matches = Queries::Tags.call(db, names: names).group_by(&:name)
      primary = matches[root]&.first
      return unless primary

      union = ([primary.tag_name] | any).take(TagFeed::LIMIT_PER_MODE)
      ids = ->(tags) { tags.flat_map { |name| matches.fetch(normalizer.normalize(name), []).map(&:id) }.uniq }
      { any_tags: ids.call(union), all_tags: ids.call(all), none_tags: ids.call(none) }
    end

    # Keep the stock settings, role checks and viewer exclusion cache policy.
    class OngoingFeed < PublicFeed
      def initialize(viewer, params, topic:)
        cast = ActiveModel::Type::Boolean.new
        super(viewer, %i(local remote only_media).index_with { |key| cast.cast(params[key]) })
        @topic = topic
      end

      def incompatible? = incompatible_feed_settings?

      def binds
        local = !!local_only?
        { local_only: local, remote_only: !!remote_only?, only_media: !!media_only?,
          excluded_accounts: account&.excluded_from_timeline_account_ids || [],
          excluded_domains: local ? [] : account&.excluded_from_timeline_domains || [] }
      end

      private

      def local_feed_setting = @topic ? Setting.local_topic_feed_access : super
      def remote_feed_setting = @topic ? Setting.remote_topic_feed_access : super
    end
    private_constant :OngoingFeed
  end
end
