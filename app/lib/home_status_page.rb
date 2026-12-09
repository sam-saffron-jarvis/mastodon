# frozen_string_literal: true

# The ordinary HomeFeed's bounded Redis window and qsql status page reads.
module HomeStatusPage
  SIGNED_BIGINT = (-(1 << 63)...(1 << 63)).freeze
  ASSOCIATIONS = Status::CACHEABLE_ASSOCIATIONS.excluding(:status_stat, :media_attachments, :preloadable_poll, :conversation, :application).freeze
  PRELOADS = [*ASSOCIATIONS, reblog: ASSOCIATIONS, thread: :account].freeze
  private_constant :SIGNED_BIGINT, :ASSOCIATIONS, :PRELOADS

  Selection = Data.define(:ids, :account_id, :limit, :filters, :oldest_window, :read_required) do
    def read_required? = read_required

    def load(db)
      return [] unless read_required?

      query = oldest_window ? HomeStatusPageQueries::OldestWindow : HomeStatusPageQueries::Newest
      query.call(db, ids:, account_id:, limit:, **filters)
    end
  end

  # Only roots and their reblogs had status stats preloaded on the reader.
  # Quoted status stats still load on demand in the rendering phase.
  def self.preload(statuses)
    return statuses if statuses.empty?

    ActiveRecord::Associations::Preloader.new(records: statuses, associations: PRELOADS).call
    occurrences = statuses + statuses.filter_map(&:reblog)
    rows = Qsql.source.with(connection_owner: Status) do |db|
      selected = occurrences.uniq(&:id)
      HomeStatusPageQueries::Payloads.call(db, ids: selected.map(&:id), poll_ids: selected.map(&:poll_id),
                                               conversation_ids: selected.map(&:conversation_id), application_ids: selected.map(&:application_id))
    end
    occurrences.each { |status| attach_payload(status, rows.fetch(status.id)) }
    statuses
  end

  def self.attach_payload(status, row)
    status.association(:status_stat).target = row
    status.association(:application).target = row.application && Doorkeeper::Application.instantiate(row.application)
    status.association(:conversation).target = row.conversation && Conversation.instantiate(row.conversation)
    status.association(:preloadable_poll).target = row.poll && Poll.instantiate(row.poll)
    status.association(:media_attachments).target = row.attachments ? row.attachments.map { |data| MediaAttachment.instantiate(data) } : []
  end
  private_class_method :attach_payload

  def self.select_candidates(redis:, account_id:, limit:, max_id:, since_id:, min_id:, filters:)
    max_id = max_id.presence&.to_i
    since_id = since_id.presence&.to_i
    min_id = min_id.presence&.to_i
    flags = {
      exclude_direct: !!filters[:exclude_direct],
      exclude_reblogs: !!filters[:exclude_reblogs],
      exclude_quotes: !!filters[:exclude_quotes],
      exclude_replies: !!filters[:exclude_replies],
    }
    filtered = flags.value?(true)
    redis_limit = [0, limit] unless filtered
    key = FeedManager.instance.key(:home, account_id)
    high = "(#{max_id || '+inf'}"
    members = if min_id.nil?
                redis.zrevrangebyscore(key, high, "(#{since_id || '-inf'}", limit: redis_limit, with_scores: true)
              else
                redis.zrangebyscore(key, "(#{min_id}", high, limit: redis_limit, with_scores: true)
              end

    # The member (not its score) is the ID. A duplicate/coercion miss consumes
    # any Redis window slot it occupied, so only drop overflow after selection.
    ids = members.filter_map do |member, _score|
      id = member.to_i
      id if SIGNED_BIGINT.cover?(id)
    end
    oldest_window = !min_id.nil? && filtered
    # Stock skips an empty reverse predicate (including Redis LIMIT 0) and
    # a lone unbindable ID. A multi-member IN is still a real kept-row read
    # after ID normalization, even if no bigint survives. The filtered forward
    # path always executes its outer SELECT. A SQL LIMIT 0 suppresses rows,
    # not the bounded read or an error on the selected connection.
    read_required = oldest_window || members.length > 1 || !ids.empty?
    Selection.new(ids:, account_id:, limit:, filters: flags, oldest_window:, read_required:)
  end
end
