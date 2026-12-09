# frozen_string_literal: true

module NativeTimeline
  # Two data flights: discover the page's dependency graph and formatter input,
  # then run the same typed reads as Home in one pipeline. Authentication stays
  # on the controller's stock before_actions. Intended for the RTT experiment.
  class MaxPipeHome < Home
    ProfileInput = Struct.new(:id, :username, :domain, :display_name, :note, :fields, :moved_to_account_id, :requested_deletion_at, :suspended_at, keyword_init: true)
    PollInput = Struct.new(:id, :domain, :options, keyword_init: true)

    class PollInputs
      def initialize(rows)
        @rows = rows
      end

      def poll_row(status) = @rows[status.poll_id]
      def poll_emoji_text(poll) = poll.options.join(' ')
    end

    # Before the detail flight, emoji discovery uses the row, profile domain
    # and poll options; Relationships.enqueue_page only traverses status rows.
    # Finish these same objects with the regular Status initializer after the
    # inputs are verified, retaining the emoji text and quotes already built.
    class GraphStatus < Status
      alias load_details initialize
      public :load_details

      def initialize(row, statuses, account, attachments) # rubocop:disable Lint/MissingSuper -- The initializer runs once in load_details.
        @row = row
        @statuses = statuses
        @account = account
        @attachments = attachments
      end
    end

    class GraphAccounts < Accounts
      def load_verified_rows(rows, settings)
        # Profile discovery only memoizes fields and emojifiable text. The
        # stability check guarantees both still match the full account rows.
        rows.each { |id, row| self[id].__setobj__(row) }
        @settings = settings
      end
    end
    private_constant :ProfileInput, :PollInput, :PollInputs, :GraphStatus, :GraphAccounts

    private

    def load_page(db, ids)
      query, binds = page_query(NativeTimelineQueries::PageGraph, ids)
      graph = query.call(db, **binds)
      return true if graph.empty?

      page = graph.select(&:page_origin)
      rows = graph.index_by(&:id)
      return false if page.empty? || page.any? { |row| row.reblog_of_id && (!rows[row.reblog_of_id] || rows[row.reblog_of_id].reblog_of_id) }
      return false if rows.values.any?(&:featured_collection)

      profiles = graph.first.profile_inputs.to_h do |input|
        profile = ProfileInput.new(**input.symbolize_keys)
        [profile.id, profile]
      end
      return false unless rows.values.all? { |row| profiles.key?(row.account_id) }

      polls = graph.first.poll_inputs.to_h do |input|
        poll = PollInput.new(**input.symbolize_keys)
        [poll.id, poll]
      end
      accounts = GraphAccounts.from_rows(profiles, @viewer_id, html: @html, content_cache: @content_cache)
      input_polls = PollInputs.new(polls)
      statuses = {}
      rows.each_value { |row| statuses[row.id] = GraphStatus.new(row, statuses, accounts[row.account_id], input_polls) }
      page_statuses = page.map { |row| statuses.fetch(row.id) }
      reads = db.pipeline do |batch|
        enqueue_details(batch, rows, profiles, accounts, emoji_texts(statuses, input_polls), page_statuses)
      end
      resolve(rows, statuses, page_statuses, profiles, polls, accounts, reads)
    end

    def enqueue_details(batch, rows, profiles, accounts, texts, page)
      status_ids = rows.keys
      poll_ids = rows.values.filter_map(&:poll_id).uniq
      [batch.call(NativeTimelineQueries::Mentions, ids: status_ids),
       batch.call(NativeTimelineQueries::Tags, ids: status_ids),
       Attachments.enqueue(batch, status_ids, poll_ids, @viewer_id),
       Accounts.enqueue_rows(batch, profiles.keys, @viewer_id),
       accounts.enqueue_emojis(batch, texts), accounts.enqueue_profile_mentions(batch),
       Relationships.enqueue_filters(batch, @viewer_id), Relationships.enqueue_page(batch, @viewer_id, page)]
    end

    def resolve(rows, statuses, page, profiles, polls, accounts, reads)
      mentions_result, tags_result, attachment_results, account_results, emojis, handles, filters, page_results = reads
      mentions = mentions_result.value
      @attachments = Attachments.new(attachment_results, @viewer_id, html: @html)
      return false if @attachments.unordered_poll_votes?

      account_rows, settings = account_results.map(&:value)
      return false unless stable_inputs?(rows, mentions, profiles, polls, account_rows)

      @tags = tags_result.value
      @accounts = accounts
      @accounts.load_verified_rows(account_rows, settings)
      @accounts.resolve_extras(emojis, handles)
      @by_id = statuses
      @by_id.each_value do |status|
        status.load_details(status.row, statuses, @accounts, mentions.fetch(status.id, EMPTY), @attachments)
      end
      @statuses = page
      @relationships = Relationships.new(@viewer_id, @statuses, @accounts, filters, page_results)
      true
    end

    # A concurrent edit between the two flights can invalidate formatter or
    # account inputs. Leave these requests to stock, rather than guessing.
    def stable_inputs?(rows, mentions, profiles, polls, accounts)
      expected_ids = rows.values.flat_map { |row| [row.account_id, row.quoted_account_id] }
      expected_ids.concat(mentions.values.flatten.map(&:account_id), @attachments.account_ids)
      return false unless expected_ids.compact.uniq.all? { |id| accounts.key?(id) }
      return false unless profiles.size == accounts.size && profiles.all? { |id, profile| stable_profile?(profile, accounts[id]) }

      rows.each_value.all? do |row|
        first = polls[row.poll_id]
        second = @attachments.poll_row(row)
        if first && second
          first.domain == second.domain && first.options == second.options
        else
          !first && !second
        end
      end
    end

    def stable_profile?(first, second)
      return false unless second

      %i(username domain display_name note fields moved_to_account_id).all? { |key| first.public_send(key) == second.public_send(key) } &&
        first.requested_deletion_at.nil? == second.requested_deletion_at.nil? &&
        first.suspended_at.nil? == second.suspended_at.nil?
    end
  end
end
