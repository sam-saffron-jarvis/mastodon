# frozen_string_literal: true

module NativeTimeline
  class Relationships
    Queries = NativeTimelineRelationshipQueries
    PINNABLE_VISIBILITIES = %w(public unlisted private).freeze
    FILTER_ACTIONS = { 0 => 'warn', 1 => 'hide', 2 => 'blur' }.freeze
    EMPTY_HASH = {}.freeze
    EMPTY_ARRAY = [].freeze

    def self.enqueue_filters(batch, viewer_id)
      return unless viewer_id

      now = Time.now.utc
      [batch.call(Queries::Filters, viewer_id: viewer_id, now: now),
       batch.call(Queries::FilterKeywords, viewer_id: viewer_id, now: now),
       batch.call(Queries::FilterStatuses, viewer_id: viewer_id, now: now)]
    end

    def self.enqueue_page(batch, viewer_id, statuses, standalone: false)
      proper_statuses = statuses.map(&:proper)
      quotes = proper_statuses.filter_map(&:quote)
      quoted_statuses = quotes.filter_map(&:quoted_status)
      # The quote on a shallow quoted status still needs a visibility decision
      # for its quoted_status_id, even though it does not render another status.
      author_ids = ((statuses + proper_statuses).map(&:account_id) + quotes.map(&:quoted_account_id)).compact.uniq
      quote_targets = (statuses + proper_statuses + quoted_statuses).filter_map do |status|
        quote = status.quote
        next unless quote&.accepted? && quote.quoted_status

        # The direct serializer has no RelationshipsPresenter to restrict lazy
        # checks. Include the actual authors of nested and denormalized quotes.
        author_ids << quote.quoted_status.account_id if standalone
        quote.quoted_status.id
      end.uniq
      author_ids.uniq! if standalone
      quote_visibility = batch.call(Queries::QuoteVisibility, viewer_id:, author_ids:, status_ids: quote_targets)
      return [author_ids, nil, quote_visibility] unless viewer_id

      status_ids = (statuses.flat_map { |status| [status.id, status.reblog_of_id] } + quotes.map(&:quoted_status_id)).compact.uniq
      conversation_statuses = proper_statuses + quoted_statuses
      conversation_statuses.concat(statuses) if standalone
      conversation_ids = conversation_statuses.filter_map(&:conversation_id).uniq
      pinnable_ids = (proper_statuses + quoted_statuses).filter_map { |status| status.id if pinnable?(status, viewer_id) }.uniq

      flags = batch.call(Queries::StatusFlags, viewer_id:, status_ids:, conversation_ids:, pinnable_status_ids: pinnable_ids, standalone:)
      [author_ids, flags, quote_visibility]
    end

    def self.pinnable?(status, viewer_id)
      !viewer_id.nil? && viewer_id == status.account_id && !status.reblog? && PINNABLE_VISIBILITIES.include?(status.visibility)
    end

    def initialize(viewer_id, statuses, accounts, filter_results, page_results, standalone: false)
      @viewer_id = viewer_id
      @accounts = accounts
      @standalone = standalone
      @author_ids, flags, quote_visibility = page_results
      @quote_visibility = quote_visibility.value
      @flags = flags ? flags.value.group_by(&:first).transform_values { |rows| rows.to_h { |_, id| [id, true] } } : EMPTY_HASH
      @filtered = filter_results ? build_filters_map(statuses, *filter_results.map(&:value)) : EMPTY_HASH
    end

    def favourited?(status)
      flag?('favourite', relationship_id(status))
    end

    def reblogged?(status)
      flag?('reblog', relationship_id(status))
    end

    def muted?(status)
      flag?('mute', status.conversation_id)
    end

    def bookmarked?(status)
      flag?('bookmark', relationship_id(status))
    end

    def pinned?(status)
      flag?('pin', status.id)
    end

    def pinnable?(status)
      self.class.pinnable?(status, @viewer_id)
    end

    def filtered(status)
      @filtered.fetch(status.id, EMPTY_ARRAY)
    end

    def quote_state(quote, quoted_status)
      return quote.state unless quote.accepted?
      return 'deleted' unless quoted_status

      @accounts.restrict_viewer_follows(@author_ids) if @viewer_id && !@standalone
      quote_filter_state(quoted_status) || quote.state
    end

    def quoted_status_visible?(quote, quoted_status)
      quote.accepted? && !quoted_status.nil? && !quoted_status.reblog? && quote_filter_state(quoted_status) != 'unauthorized'
    end

    def quote_approval(status)
      status = status.proper
      policy = InteractionPolicy.new(status.quote_approval_policy)
      {
        automatic: policy.automatic.as_keys,
        manual: policy.manual.as_keys,
        current_user: quote_policy_for_viewer(status, policy),
      }
    end

    private

    def relationship_id(status)
      @standalone ? status.proper.id : status.id
    end

    def flag?(kind, id)
      @flags.fetch(kind, EMPTY_HASH).key?(id)
    end

    def build_filters_map(statuses, filters, keywords, filter_statuses)
      now = Time.now.utc
      rules = (keywords.keys | filter_statuses.keys).filter_map do |id|
        filter = filters[id]
        next if filter.nil? || (filter.expires_at && filter.expires_at < now)

        regexp = Regexp.union(keywords[id].map { |keyword| keyword_regex(keyword) }) if keywords.key?(id)
        status_ids = filter_statuses[id]&.map(&:status_id)
        rendered = { id: id.to_s, title: filter.phrase, context: filter.context, expires_at: filter.expires_at, filter_action: FILTER_ACTIONS[filter.action] }
        [rendered, regexp, status_ids]
      end
      return EMPTY_HASH if rules.empty?

      searchable_texts = {}
      targets = statuses.flat_map do |status|
        rows = [status, status.proper.quote&.quoted_status]
        rows << status.proper if @standalone
        rows
      end.compact.uniq(&:id)
      targets.each_with_object({}) do |status, result|
        proper = status.proper
        status_ids = [status.id, status.reblog_of_id].compact
        matches = rules.filter_map do |filter, regexp, filter_status_ids|
          keyword = regexp&.match((searchable_texts[proper.id] ||= searchable_text(proper)))
          matched_statuses = status_ids & filter_status_ids if filter_status_ids
          next if keyword.nil? && (matched_statuses.nil? || matched_statuses.empty?)

          { filter: filter, keyword_matches: keyword && [keyword.to_s], status_matches: matched_statuses&.map(&:to_s) }
        end
        next if matches.empty?

        result[status.id] = matches
        result[status.reblog_of_id] = matches if status.reblog? && !@standalone
      end
    end

    def keyword_regex(rule)
      escaped = Regexp.escape(rule.keyword)
      return /#{escaped}/i unless rule.whole_word

      start_boundary = '\b' if /\A[[:word:]]/.match?(rule.keyword)
      end_boundary = '\b' if /[[:word:]]\z/.match?(rule.keyword)
      /(?mix:#{start_boundary}#{escaped}#{end_boundary})/
    end

    def searchable_text(status)
      [
        status.spoiler_text,
        PlainTextFormatter.new(status.text, status.local?).to_s,
        status.preloadable_poll&.options&.join("\n\n"),
        status.ordered_media_attachments.map(&:description).join("\n\n"),
      ].compact.join("\n\n")
    end

    def quote_filter_state(status)
      return if @viewer_id == status.account_id

      visibility = @quote_visibility[status.id]
      if visibility.nil? || !policy_allows_show?(status, visibility)
        'unauthorized'
      elsif visibility.blocked_domain
        'blocked_domain'
      elsif visibility.blocked_account
        'blocked_account'
      elsif visibility.muted_account
        'muted_account'
      end
    end

    def policy_allows_show?(status, visibility)
      return false unless visibility.author_available

      case status.visibility
      when 'direct', 'limited'
        visibility.mentioned
      when 'private'
        visibility.mentioned || (visibility.author_preloaded && @accounts.following?(status.account_id))
      else
        !visibility.blocked_by_author && !visibility.blocked_by_author_domain
      end
    end

    def quote_policy_for_viewer(status, policy)
      return 'denied' if @viewer_id.nil? || status.visibility == 'direct' || status.reblog?
      return 'automatic' if @viewer_id == status.account_id || sub_policy_allows_viewer?(status, policy.automatic)
      return 'manual' if sub_policy_allows_viewer?(status, policy.manual)
      return 'unknown' if policy.automatic.unsupported_policy? || policy.manual.unsupported_policy?

      'denied'
    end

    def sub_policy_allows_viewer?(status, policy)
      policy.public? ||
        (policy.followers? && @accounts.following?(status.account_id)) ||
        (policy.following? && @accounts[status.account_id]&.follows_viewer)
    end
  end
end
