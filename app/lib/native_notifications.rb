# frozen_string_literal: true

class NativeNotifications
  Queries = NativeNotificationQueries
  STATUS_TYPES = %w(favourite reblog status mention poll update quote quoted_update).freeze
  SUPPORTED_TYPES = (STATUS_TYPES + %w(follow follow_request admin.sign_up admin.report)).freeze
  GROUPABLE_TYPES = Notification::GROUPABLE_NOTIFICATION_TYPES.map(&:to_s).freeze
  TYPES = Notification::TYPES.map(&:to_s).freeze
  PARTIAL_ACCOUNT_KEYS = %i(id acct locked bot url avatar avatar_static avatar_description).freeze

  Group = Data.define(:notification, :key, :account_ids, :count, :latest_id, :min_id, :latest_at)
  FallbackNotification = Data.define(:type, :report)
  FallbackReport = Data.define(:target_account)

  attr_reader :notifications, :fallback_reason

  def initialize(viewer_id, limit:, max_id:, min_id:, since_id:, partial_avatars:, include_filtered:, types:, exclude_types:, grouped_types:, supported_types:)
    @viewer_id = viewer_id
    @limit = limit
    @max_id = max_id
    @min_id = min_id
    @since_id = since_id
    @partial_avatars = partial_avatars
    @include_filtered = include_filtered
    @types = (types.presence || TYPES) & TYPES
    @types -= Array(exclude_types)
    @grouped_types = grouped_types.presence
    @supported_types = supported_types
  end

  def load
    @groups = @account_ids = @partial_account_ids = []
    if @limit.zero? || @types.empty?
      @notifications = []
      return true
    end

    Qsql.with do |db|
      @notifications = load_notifications(db)
      next true if @notifications.empty?

      unless @notifications.all? { |notification| SUPPORTED_TYPES.include?(notification.type) }
        @fallback_reason = :unsupported_type
        next false
      end

      @fallback_reason = :render_data unless load_group_data(db)
      @fallback_reason.nil?
    end
  end

  def json
    accounts = @status_page&.accounts
    payload = { accounts: @account_ids.map { |id| accounts.render(id) } }
    payload[:partial_accounts] = @partial_account_ids.map { |id| accounts.render(id).slice(*PARTIAL_ACCOUNT_KEYS) } if @partial_avatars
    payload[:statuses] = @status_page ? @status_page.statuses.map { |status| @status_page.render(status) } : []
    payload[:notification_groups] = @groups.map { |group| render_group(group, accounts) }
    ActiveSupport::JSON.encode(payload, escape: false)
  end

  private

  def load_notifications(db)
    parts = [@min_id ? :ascending : :descending]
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
    if @max_id
      parts << :before
      binds[:before_id] = @max_id
    end
    if (after_id = @min_id || @since_id)
      parts << :after
      binds[:after_id] = after_id
    end
    Queries::Page.variant(*parts).call(db, **binds)
  end

  def load_group_data(db)
    group_keys = @notifications.filter_map { |notification| group_key(notification) }
    status_ids = @notifications.filter_map(&:status_id).uniq
    report_ids = @notifications.filter_map { |notification| notification.activity_id if notification.type == 'admin.report' }.uniq
    summaries, statuses, reports = db.pipeline do |batch|
      [load_summaries(batch, group_keys.uniq),
       batch.call(NativeTimelineQueries::Related, ids: status_ids),
       batch.call(Queries::Reports, ids: report_ids)]
    end.map(&:value)
    @reports = reports
    @groups = @notifications.map { |notification| build_group(notification, summaries) }
    return false if @groups.any?(&:nil?)

    load_accounts
    account_ids = @account_ids + @partial_account_ids + reports.values.map(&:target_account_id)
    @status_page = NativeTimeline::StatusPage.new(@viewer_id)
    statuses_by_id = statuses.index_by(&:id)
    return false unless @status_page.load(db, status_ids.filter_map { |id| statuses_by_id[id] }, account_ids: account_ids)
    return false unless account_ids.all? { |id| @status_page.accounts[id] }

    @statuses_by_id = @status_page.statuses.index_by(&:id)
    true
  end

  def load_summaries(batch, group_keys)
    # The stock controller extends the range at the ends of a short page.
    incomplete = @notifications.size < @limit
    lower_id = if incomplete && !@min_id
                 @since_id ? @since_id + 1 : 0
               else
                 @notifications.last.id
               end
    binds = { viewer_id: @viewer_id, group_keys: group_keys, lower_id: lower_id, sample_size: NotificationGroup::SAMPLE_ACCOUNTS_SIZE }
    if incomplete && @min_id
      return batch.call(Queries::GroupDetails, **binds) unless @max_id

      batch.call(Queries::GroupDetails.variant(:exclusive), **binds, upper_id: @max_id)
    else
      batch.call(Queries::GroupDetails.variant(:inclusive), **binds, upper_id: @notifications.first.id)
    end
  end

  def group_key(notification)
    # Stock presentation uses the decoded type, unlike the SQL page walk.
    notification.group_key.presence if (@grouped_types || GROUPABLE_TYPES).include?(notification.type)
  end

  def build_group(notification, summaries)
    if (key = group_key(notification))
      return unless (summary = summaries[key])

      Group.new(notification, key, summary.sample_account_ids, summary.notifications_count, summary.latest_id, summary.min_id, summary.latest_at)
    else
      Group.new(notification, "ungrouped-#{notification.id}", [notification.from_account_id], 1, notification.id, notification.id, notification.created_at)
    end
  end

  def load_accounts
    @account_ids = []
    @partial_account_ids = []
    if @partial_avatars
      @account_ids = @groups.map { |group| group.account_ids.first }.uniq
      @partial_account_ids = @groups.flat_map { |group| group.account_ids.drop(1) }.uniq - @account_ids
    else
      @account_ids = @groups.flat_map(&:account_ids).uniq
    end
  end

  def render_group(group, accounts)
    notification = group.notification
    payload = {
      group_key: group.key,
      notifications_count: group.count,
      type: notification.type,
      most_recent_notification_id: group.latest_id,
      page_min_id: group.min_id.to_s,
      page_max_id: group.latest_id.to_s,
      latest_page_notification_at: group.latest_at,
    }
    fallback = render_fallback(group, accounts)
    payload[:fallback] = fallback if fallback
    payload[:sample_account_ids] = group.account_ids.map(&:to_s)

    if STATUS_TYPES.include?(notification.type)
      payload[:status_id] = @statuses_by_id[notification.status_id]&.id&.to_s
    elsif notification.type == 'admin.report'
      payload[:report] = render_report(@reports[notification.activity_id], accounts)
    end
    payload
  end

  def render_fallback(group, accounts)
    return if @supported_types.nil?

    type = group.notification.type.to_sym
    return if Notification::PROPERTIES.dig(type, :baseline) || @supported_types.include?(type.to_s)

    report = @reports[group.notification.activity_id] if type == :'admin.report'
    report = FallbackReport.new(accounts[report.target_account_id]) if report
    # Reuse the localized stock text and links without loading Active Record objects.
    notification = FallbackNotification.new(type, report)
    model = NotificationGroup.new(notification:, sample_accounts: group.account_ids.map { |id| accounts[id] })
    serializer = REST::NotificationGroupSerializer.new(model, supported_notification_types: @supported_types)
    serializer.fallback if serializer.needs_fallback?
  end

  def render_report(report, accounts)
    return unless report

    {
      id: report.id.to_s,
      action_taken: report.action_taken_at.present?,
      action_taken_at: report.action_taken_at,
      category: Report.categories.key(report.category),
      comment: report.comment,
      forwarded: report.forwarded,
      created_at: report.created_at,
      status_ids: report.status_ids&.map(&:to_s),
      rule_ids: report.rule_ids&.map(&:to_s),
      collection_ids: report.collection_ids.map(&:to_s),
      target_account: accounts.render(report.target_account_id),
    }
  end
end
