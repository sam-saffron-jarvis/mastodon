# frozen_string_literal: true

class Api::V2::NotificationsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, except: [:clear, :dismiss]
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: [:clear, :dismiss]
  before_action :require_user!
  after_action :insert_pagination_headers, only: :index

  DEFAULT_NOTIFICATIONS_LIMIT = 40
  DEFAULT_NOTIFICATIONS_COUNT_LIMIT = 100
  MAX_NOTIFICATIONS_COUNT_LIMIT = 1_000

  def index
    presenter, relationships, targets = with_read_replica do
      selection = notification_page
      @notifications = MastodonOTELTracer.in_span('Api::V2::NotificationsController#load_notifications') { selection.load }
      groups = MastodonOTELTracer.in_span('Api::V2::NotificationsController#load_grouped_notifications') do
        selection.groups(@notifications)
      end
      statuses = @notifications.filter_map(&:target_status)
      flags = StatusRelationshipsPresenter.new(statuses, current_user.account_id, batch_flags: true)
      [GroupedNotificationsPresenter.new(groups, expand_accounts: expand_accounts_param), flags, statuses]
    end

    HomeStatusPage.preload_render_quote_accounts(targets)
    report_collection_ids = GroupedNotificationPage.preload_render_reports(@notifications)

    MastodonOTELTracer.in_span('Api::V2::NotificationsController#index rendering') do |span|
      span.add_attributes(
        'app.notification_grouping.count' => presenter.notification_groups.size,
        'app.notification_grouping.account.count' => presenter.accounts.size,
        'app.notification_grouping.partial_account.count' => presenter.partial_accounts.size,
        'app.notification_grouping.status.count' => targets.size,
        'app.notification_grouping.status.unique_count' => presenter.statuses.size,
        'app.notification_grouping.expand_accounts_param' => expand_accounts_param
      )

      page = REST::Timeline.new(current_user, relationships,
                                expand_accounts: expand_accounts_param, supported_notification_types: params[:supported_types],
                                everyone_role_loader: notification_everyone_role_loader, report_collection_ids:,
                                poll_read_source: GroupedNotificationPollReads,
                                render_polls: GroupedNotificationPage.render_polls(presenter.statuses, current_account.id))
      render json: ActiveSupport::JSON.encode(page.notifications(presenter), escape: false)
    end
  end

  def unread_count
    limit = limit_param(DEFAULT_NOTIFICATIONS_COUNT_LIMIT, MAX_NOTIFICATIONS_COUNT_LIMIT)
    with_read_replica do
      count = NotificationInbox.unread_count(current_user, limit:, filters: browserable_params, include_filtered: truthy_param?(:include_filtered), grouped: true)
      render json: { count: count }
    end
  end

  def show
    @notification = NotificationInbox.find_visible_group!(current_account.id, params[:group_key])
    presenter = GroupedNotificationsPresenter.new(GroupedNotificationPage::Groups.load([@notification]))
    render json: presenter, serializer: REST::DedupNotificationGroupSerializer, supported_notification_types: params[:supported_types]
  end

  def clear
    NotificationInbox.clear(current_account.id)
    render_empty
  end

  def dismiss
    NotificationInbox.dismiss_group(current_account.id, params[:group_key])
    render_empty
  end

  private

  def notification_everyone_role_loader
    -> { @notification_everyone_role ||= NativeApiAuth.everyone_role }
  end

  def notification_page
    cursors = params.slice(:max_id, :since_id, :min_id, :grouped_types).permit(:max_id, :since_id, :min_id, grouped_types: [])
    GroupedNotificationPage.new(current_account.id, limit: limit_param(DEFAULT_NOTIFICATIONS_LIMIT), filters: browserable_params,
                                                   cursors:, include_filtered: truthy_param?(:include_filtered))
  end

  def next_path
    api_v2_notifications_url pagination_params(max_id: pagination_max_id) unless @notifications.empty?
  end

  def prev_path
    api_v2_notifications_url pagination_params(min_id: pagination_since_id) unless @notifications.empty?
  end

  def pagination_collection
    @notifications
  end

  def browserable_params
    params.slice(:include_filtered, :types, :exclude_types, :grouped_types).permit(:include_filtered, types: [], exclude_types: [], grouped_types: [])
  end

  def pagination_params(core_params)
    params.slice(:limit, :include_filtered, :types, :exclude_types, :grouped_types, :supported_types)
      .permit(:limit, :include_filtered, types: [], exclude_types: [], grouped_types: [], supported_types: [])
      .merge(core_params)
  end

  def expand_accounts_param
    case params[:expand_accounts]
    when nil, 'full'
      'full'
    when 'partial_avatars'
      'partial_avatars'
    else
      raise Mastodon::InvalidParameterError, "Invalid value for 'expand_accounts': '#{params[:expand_accounts]}', allowed values are 'full' and 'partial_avatars'"
    end
  end
end
