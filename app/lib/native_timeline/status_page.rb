# frozen_string_literal: true

module NativeTimeline
  class StatusPage
    EMPTY = [].freeze

    attr_reader :statuses, :accounts

    def initialize(viewer_id, content_cache: nil, pipelined: true, standalone: false)
      @viewer_id = viewer_id
      @html = Html.new
      @content_cache = content_cache
      @pipelined = pipelined
      @standalone = standalone
    end

    def load(db, page, account_ids: EMPTY, follow_scope: nil)
      load_statuses(db, page, account_ids:, follow_scope:)
    end

    def render(status)
      @renderer ||= Renderer.new(@viewer_id, @accounts, @attachments, @relationships, @tags, html: @html, content_cache: @content_cache)
      @renderer.status_json(status)
    end

    private

    def load_statuses(db, page, account_ids: EMPTY, filter_results: nil, follow_scope: nil)
      rows = page.index_by(&:id)
      load_related(db, page.map(&:reblog_of_id), rows)
      return false if page.any? { |row| row.reblog_of_id && (!rows[row.reblog_of_id] || rows[row.reblog_of_id].reblog_of_id) }

      primary = rows.values
      load_related(db, primary.map(&:quoted_status_id), rows)
      # A shallow status still needs its quote target for policy and local text formatting.
      load_related(db, primary.filter_map { |row| rows[row.quoted_status_id]&.quoted_status_id }, rows)
      return false if rows.values.any?(&:featured_collection)

      return false unless load_details(db, rows, account_ids, follow_scope)
      @statuses = page.map { |row| @by_id.fetch(row.id) }
      emoji_result, mention_result, filter_results, page_results = QueryBatch.run(db, pipelined: @pipelined) do |batch|
        [@accounts.enqueue_emojis(batch, emoji_texts),
         @accounts.enqueue_profile_mentions(batch),
         filter_results || Relationships.enqueue_filters(batch, @viewer_id),
         Relationships.enqueue_page(batch, @viewer_id, @statuses, standalone: @standalone)]
      end
      @accounts.resolve_extras(emoji_result, mention_result)
      @relationships = Relationships.new(@viewer_id, @statuses, @accounts, filter_results, page_results, standalone: @standalone)
      true
    end

    def load_related(db, ids, rows)
      related = NativeTimelineQueries::Related.call(db, ids: ids.compact.uniq.reject { |id| rows.key?(id) })
      related.each { |row| rows[row.id] = row }
    end

    def load_details(db, rows, account_ids, follow_scope)
      status_ids = rows.keys
      account_ids = account_ids.dup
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
      @accounts = Accounts.new(db, account_ids.uniq, @viewer_id, html: @html, content_cache: @content_cache, pipelined: @pipelined, follow_scope:)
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
