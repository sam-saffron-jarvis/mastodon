# frozen_string_literal: true

module NativeTimeline
  class Home
    include Redisable

    EMPTY = [].freeze

    attr_reader :statuses

    def initialize(viewer_id, limit, max_id, content_cache: nil, pipelined: true)
      @viewer_id = viewer_id
      @limit = limit
      @max_id = max_id
      @html = Html.new
      @content_cache = content_cache
      @pipelined = pipelined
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

      renderer = Renderer.new(@viewer_id, @accounts, @attachments, @relationships, @tags, html: @html, content_cache: @content_cache)
      # Rails passes escape: false to the stock serializer for an application/json response.
      payload = statuses.map { |status| renderer.status_json(status) }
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

      rows = page.index_by(&:id)
      load_related(db, page.map(&:reblog_of_id), rows)
      return false if page.any? { |row| row.reblog_of_id && (!rows[row.reblog_of_id] || rows[row.reblog_of_id].reblog_of_id) }

      primary = rows.values
      load_related(db, primary.map(&:quoted_status_id), rows)
      # A shallow status still needs its quote target for policy and local text formatting.
      load_related(db, primary.filter_map { |row| rows[row.quoted_status_id]&.quoted_status_id }, rows)
      return false if rows.values.any?(&:featured_collection)

      return false unless load_details(db, rows)
      @statuses = page.map { |row| @by_id.fetch(row.id) }
      emoji_result, mention_result, page_results = QueryBatch.run(db, pipelined: @pipelined) do |batch|
        [@accounts.enqueue_emojis(batch, emoji_texts),
         @accounts.enqueue_profile_mentions(batch),
         Relationships.enqueue_page(batch, @viewer_id, @statuses)]
      end
      @accounts.resolve_extras(emoji_result, mention_result)
      @relationships = Relationships.new(@viewer_id, @statuses, @accounts, filter_results, page_results)
      true
    end

    def load_related(db, ids, rows)
      related = NativeTimelineQueries::Related.call(db, ids: ids.compact.uniq.reject { |id| rows.key?(id) })
      related.each { |row| rows[row.id] = row }
    end

    def load_details(db, rows)
      status_ids = rows.keys
      account_ids = []
      poll_ids = []
      rows.each_value do |row|
        account_ids << row.account_id
        account_ids << row.quoted_account_id if row.quoted_account_id
        poll_ids << row.poll_id if row.poll_id
      end
      mentions_result, tags_result, attachment_results = QueryBatch.run(db, pipelined: @pipelined) do |batch|
        [batch.call(NativeTimelineQueries::Mentions, ids: status_ids),
         batch.call(NativeTimelineQueries::Tags, ids: status_ids),
         Attachments.enqueue(batch, status_ids, poll_ids.uniq, @viewer_id)]
      end
      mentions = mentions_result.value
      @tags = tags_result.value
      @attachments = Attachments.new(attachment_results, @viewer_id, html: @html)
      return false if @attachments.unordered_poll_votes?

      mentions.each_value { |group| group.each { |mention| account_ids << mention.account_id } }
      account_ids.concat(@attachments.account_ids)
      @accounts = Accounts.new(db, account_ids.uniq, @viewer_id, html: @html, content_cache: @content_cache, pipelined: @pipelined)
      @by_id = build_statuses(rows, @accounts, mentions, @attachments)
      true
    end

    def build_statuses(rows, accounts, mentions, attachments)
      {}.tap do |statuses|
        rows.each_value do |row|
          statuses[row.id] = Status.new(row, statuses, accounts, mentions.fetch(row.id, EMPTY), attachments)
        end
      end
    end

    def emoji_texts(statuses = @by_id, attachments = @attachments)
      texts = Hash.new { |hash, domain| hash[domain] = [] }
      statuses.each_value do |status|
        domain = status.account.domain
        texts[domain] << status.emoji_text
        # The status scans the poll options in its own domain, but the poll
        # scans them in its author's domain. These can differ on stored rows.
        poll = attachments.poll_row(status)
        texts[poll.domain] << attachments.poll_emoji_text(poll) if poll && poll.domain != domain
      end
      texts
    end
  end
end
