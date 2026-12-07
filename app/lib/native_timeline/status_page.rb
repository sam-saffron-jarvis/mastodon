# frozen_string_literal: true

module NativeTimeline
  class StatusPage
    EMPTY = [].freeze

    attr_reader :statuses, :accounts

    def initialize(viewer_id)
      @viewer_id = viewer_id
    end

    def load(db, page, account_ids: EMPTY, follow_scope: nil)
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
      @relationships = Relationships.new(db, @viewer_id, @statuses, @accounts)
      true
    end

    def render(status)
      @renderer ||= Renderer.new(@viewer_id, @accounts, @attachments, @relationships, @tags)
      @renderer.status_json(status)
    end

    private

    def load_related(db, ids, rows)
      related = NativeTimelineQueries::Related.call(db, ids: ids.compact.uniq.reject { |id| rows.key?(id) })
      related.each { |row| rows[row.id] = row }
    end

    def load_details(db, rows, account_ids, follow_scope)
      mentions, tags = db.pipeline do |batch|
        [batch.call(NativeTimelineQueries::Mentions, ids: rows.keys), batch.call(NativeTimelineQueries::Tags, ids: rows.keys)]
      end.map(&:value)
      @tags = tags
      @attachments = Attachments.new(db, rows.keys, rows.values.filter_map(&:poll_id).uniq, @viewer_id)
      return false if @attachments.unordered_poll_votes?

      account_ids = account_ids + rows.values.flat_map { |row| [row.account_id, row.quoted_account_id] }
      account_ids.concat(mentions.values.flatten.map(&:account_id), @attachments.account_ids)
      @accounts = Accounts.new(db, account_ids.compact.uniq, @viewer_id, follow_scope: follow_scope)
      @by_id = {}
      rows.each_value do |row|
        @by_id[row.id] = Status.new(row, @by_id, @accounts, mentions.fetch(row.id, EMPTY), @attachments)
      end
      texts = Hash.new { |hash, domain| hash[domain] = [] }
      @by_id.each_value do |status|
        domain = status.account.domain
        texts[domain] << Renderer.emoji_text(status, @attachments)
        # The status and its poll can resolve emoji from different domains.
        poll = @attachments.poll_row(status)
        texts[poll.domain] << poll.options.join(' ') if poll && poll.domain != domain
      end
      @accounts.load_emojis(db, texts)
      true
    end
  end
end
