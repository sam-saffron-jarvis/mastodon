# frozen_string_literal: true

# Paging uses stored types. Presentation groups use decoded types, including
# legacy activities with a missing type. Keep those two decisions separate.
class GroupedNotificationPage
  SIGNED_BIGINT = StatusGraph::Record::ID_RANGE
  TYPES = Notification::TYPES.map(&:to_s).freeze
  GROUPABLE_TYPES = Notification::GROUPABLE_NOTIFICATION_TYPES.map(&:to_s).freeze
  private_constant :SIGNED_BIGINT, :TYPES, :GROUPABLE_TYPES

  class Occurrence
    delegate :id, :account_id, :created_at, :activity_id, :from_account_id, :status_id, to: :@row
    attr_reader :type, :display_group_key
    attr_accessor :target_status, :report

    def initialize(row, grouped_types)
      @row = row
      @type = Notification.type_for(row.raw_type, row.activity_type)
      @display_group_key = row.group_key.presence if grouped_types.include?(@type)
    end

    # Only events with a separate activity lookup need the model. Ordinary
    # posts, reactions, follows and batched reports already have their payload.
    delegate :target_collection, :account_relationship_severance_event, :account_warning, :generated_annual_report, to: :event

    private

    def event
      @event ||= Notifications.from_row(@row)
    end
  end

  # These associations were lazy on the direct page, so load them on the
  # rendering connection rather than taking a new snapshot on the replica.
  def self.preload_render_reports(notifications)
    preload_render_reads(notifications).first
  end

  def self.preload_render_reads(notifications, statuses = [], poll_statuses: [], viewer_id: nil)
    report_notifications = notifications.select { |notification| notification.type == :'admin.report' }
    report_ids = report_notifications.map(&:activity_id).uniq
    quotes, targets, quote_ids = HomeStatusPage.quote_account_scope(statuses)
    polls = poll_statuses.filter_map(&:preloadable_poll).uniq(&:id)
    poll_binds = if polls.empty?
                   nil
                 else
                   { viewer_id:, poll_ids: polls.map(&:id), owner_ids: polls.map(&:account_id) }
                 end
    return [nil, nil] if report_ids.empty? && quote_ids.empty? && poll_binds.nil?

    if report_ids.empty?
      source = poll_binds ? GroupedNotificationPollReads : HomeTimelineDatabase
      report_collection_ids, poll_rows = source.with(connection_owner: ApplicationRecord) do |db|
        quote_rows, poll_results = db.pipeline do |batch|
          [batch.call(HomeStatusPageQueries::Authors, ids: quote_ids),
           (batch.call(Queries::RenderPolls, **poll_binds) if poll_binds)]
        end
        unless quote_ids.empty?
          HomeStatusPage.attach_quote_accounts(quotes, targets, HomeStatusPage.build_authors(quote_rows.value))
        end
        [nil, poll_results&.value]
      end
      return [report_collection_ids, poll_rows]
    end

    rows, report_collection_ids = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      quote_rows, report_rows = db.pipeline do |batch|
        [batch.call(HomeStatusPageQueries::Authors, ids: quote_ids),
         batch.call(Queries::Reports, ids: report_ids)]
      end
      unless quote_ids.empty?
        HomeStatusPage.attach_quote_accounts(quotes, targets, HomeStatusPage.build_authors(quote_rows.value))
      end
      report_rows = report_rows.value
      if poll_binds
        [report_rows, nil]
      else
        author_ids = report_rows.values.map(&:target_account_id).uniq
        accounts = HomeStatusPage.load_authors(db, author_ids)
        [report_rows, assign_reports(report_notifications, report_rows, accounts)]
      end
    end
    return [report_collection_ids, nil] unless poll_binds

    author_rows, poll_rows = GroupedNotificationPollReads.with(connection_owner: ApplicationRecord) do |db|
      report_author_rows, poll_results = db.pipeline do |batch|
        [batch.call(HomeStatusPageQueries::Authors, ids: rows.values.map(&:target_account_id).uniq),
         batch.call(Queries::RenderPolls, **poll_binds)]
      end
      [report_author_rows.value, poll_results.value]
    end
    accounts = HomeStatusPage.build_authors(author_rows)
    [assign_reports(report_notifications, rows, accounts), poll_rows]
  end

  def self.assign_reports(report_notifications, rows, accounts)
    reports = rows.transform_values do |row|
      Report.instantiate(row.to_h.except(:collection_ids).stringify_keys).tap do |report|
        report.preload_target_account(accounts[report.target_account_id])
      end
    end

    report_notifications.each do |notification|
      notification.report = reports[notification.activity_id]
    end
    rows.transform_values(&:collection_ids)
  end
  private_class_method :assign_reports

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
    @upper_cursor = cursors[:max_id]&.to_i
    @lower_cursor = cursors[:since_id]&.to_i
    @before_id = cursors[:max_id].presence&.to_i
    @after_id = cursors[@ascending ? :min_id : :since_id].presence&.to_i
    @include_filtered = include_filtered
  end

  def load
    return [] if @limit.zero? || @types.empty?
    return [] if (@before_id && @before_id <= SIGNED_BIGINT.begin) || (@after_id && @after_id >= SIGNED_BIGINT.end)

    HomeTimelineDatabase.with do |db|
      grouped_types = @grouped_types&.map(&:to_sym) || Notification::GROUPABLE_NOTIFICATION_TYPES
      page = load_rows(db).map { |row| Occurrence.new(row, grouped_types) }
      rows = HomeStatusPageQueries::Related.call(db, ids: page.filter_map(&:status_id).uniq)
      statuses = HomeStatusPage.project(rows.values).index_by(&:id)
      HomeStatusPage.preload_quote_targets(statuses.values)
      page.each { |item| item.target_status = statuses[item.status_id] }
    end
  end

  # A short page extends to the original cursor, not just the last
  # representative. The upper cursor is exclusive when walking forwards.
  def groups(notifications)
    return [] if notifications.empty?

    newest = notifications.first.id
    oldest = notifications.last.id
    range = if notifications.size >= @limit
              oldest..newest
            elsif @ascending
              oldest...@upper_cursor
            else
              (@lower_cursor&.next)..newest
            end
    Groups.load(notifications, pagination_range: range)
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
