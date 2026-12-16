# frozen_string_literal: true

# Select the notification occurrences while retaining the model and the stock
# presentation/grouping phases. The raw type is needed for legacy rows.
class GroupedNotificationPage
  SIGNED_BIGINT = StatusGraph::Record::ID_RANGE
  TYPES = Notification::TYPES.map(&:to_s).freeze
  GROUPABLE_TYPES = Notification::GROUPABLE_NOTIFICATION_TYPES.map(&:to_s).freeze
  COLUMNS = %w(id account_id created_at updated_at filtered from_account_id activity_id activity_type group_key).freeze
  private_constant :SIGNED_BIGINT, :TYPES, :GROUPABLE_TYPES, :COLUMNS

  # These associations were lazy on the direct page, so load them on the
  # rendering connection rather than taking a new snapshot on the replica.
  def self.preload_render_reports(notifications)
    report_notifications = notifications.select { |notification| notification.type == :'admin.report' }
    return if report_notifications.empty?

    HomeTimelineDatabase.with do |db|
      rows = Queries::Reports.call(db, ids: report_notifications.map(&:activity_id).uniq)
      accounts = HomeStatusPage.load_authors(db, rows.values.map(&:target_account_id).uniq)
      reports = rows.transform_values do |row|
        Report.instantiate(row.to_h.except(:collection_ids).stringify_keys).tap do |report|
          report.preload_target_account(accounts[report.target_account_id])
        end
      end

      report_notifications.each do |notification|
        notification.preload_report(reports[notification.activity_id])
      end
      rows.transform_values(&:collection_ids)
    end
  end

  def self.render_polls(statuses, viewer_id)
    polls = statuses.filter_map(&:preloadable_poll).uniq(&:id)
    return if polls.empty?

    GroupedNotificationPollReads.with(connection_owner: ApplicationRecord) do |db|
      Queries::RenderPolls.call(db, viewer_id:, poll_ids: polls.map(&:id), owner_ids: polls.map(&:account_id))
    end
  end

  def self.accounts(viewer_id, group_key, limit:, max_id:, since_id:)
    before_id = max_id.presence&.to_i
    after_id = since_id.presence&.to_i
    return [[], []] if limit.zero? || (before_id && before_id <= SIGNED_BIGINT.begin) || (after_id && after_id >= SIGNED_BIGINT.end)

    query = Queries::AccountOccurrences
    binds = { viewer_id:, group_key:, limit: }
    parts = []
    if before_id && SIGNED_BIGINT.cover?(before_id)
      parts << :before
      binds[:before_id] = before_id
    end
    if after_id && SIGNED_BIGINT.cover?(after_id)
      parts << :after
      binds[:after_id] = after_id
    end
    query = query.variant(*parts) unless parts.empty?

    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      rows = query.call(db, **binds)
      authors = HomeStatusPage.load_authors(db, rows.map(&:from_account_id).uniq)
      [rows, rows.filter_map { |row| authors[row.from_account_id] }]
    end
  end

  def initialize(viewer_id, limit:, filters:, cursors:, include_filtered:)
    @viewer_id = viewer_id
    @limit = limit
    @types = (Array(filters[:types]).presence || TYPES) & TYPES
    @types -= Array(filters[:exclude_types])
    @grouped_types = cursors[:grouped_types].presence
    @ascending = cursors[:min_id].present?
    @before_id = cursors[:max_id].presence&.to_i
    @after_id = cursors[@ascending ? :min_id : :since_id].presence&.to_i
    @include_filtered = include_filtered
  end

  def load
    return [] if @limit.zero? || @types.empty?
    return [] if (@before_id && @before_id <= SIGNED_BIGINT.begin) || (@after_id && @after_id >= SIGNED_BIGINT.end)

    HomeTimelineDatabase.with do |db|
      page = load_rows(db)
      authors = HomeStatusPage.load_authors(db, page.map(&:from_account_id).uniq)
      statuses = HomeStatusPage.load_related(page.filter_map(&:status_id).uniq)
      HomeStatusPage.preload(statuses.values)
      HomeStatusPage.preload_quote_targets(statuses.values)
      page.map do |row|
        Notification.instantiate(row.to_h.stringify_keys.slice(*COLUMNS).merge('type' => row.raw_type)).tap do |notification|
          notification.preload_from_account(authors[row.from_account_id])
          notification.preload_page_target_status(statuses[row.status_id])
        end
      end
    end
  end

  private

  def load_rows(db)
    parts = [@ascending ? :ascending : :descending]
    binds = { viewer_id: @viewer_id, limit: @limit }
    parts << :unfiltered unless @include_filtered
    if @types.size != TYPES.size
      parts << :filter_types
      binds[:types] = @types
    end
    if @grouped_types
      parts << :group_types
      binds[:grouped_types] = @grouped_types & GROUPABLE_TYPES
    end
    if @before_id && SIGNED_BIGINT.cover?(@before_id)
      parts << :before
      binds[:before_id] = @before_id
    end
    if @after_id && SIGNED_BIGINT.cover?(@after_id)
      parts << :after
      binds[:after_id] = @after_id
    end
    Queries::Page.variant(*parts).call(db, **binds)
  end
end
