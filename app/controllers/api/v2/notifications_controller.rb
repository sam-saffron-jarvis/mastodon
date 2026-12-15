# frozen_string_literal: true

class Api::V2::NotificationsController < Api::BaseController
  include Api::NativePolledRead

  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, except: [:clear, :dismiss]
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: [:clear, :dismiss]
  before_action :require_user!
  after_action :insert_pagination_headers, only: :index

  DEFAULT_NOTIFICATIONS_LIMIT = 40
  DEFAULT_NOTIFICATIONS_COUNT_LIMIT = 100
  MAX_NOTIFICATIONS_COUNT_LIMIT = 1_000
  NATIVE_ARRAY_PARAMS = %w(types exclude_types grouped_types supported_types).freeze
  NATIVE_CURSOR_PARAMS = %w(limit max_id min_id since_id).freeze
  NATIVE_INDEX_PARAMS = (%w(controller action format expand_accounts include_filtered) + NATIVE_CURSOR_PARAMS + NATIVE_ARRAY_PARAMS).freeze

  def index
    return if show_native_notifications

    with_read_replica do
      @notifications = load_notifications
      @grouped_notifications = load_grouped_notifications
      @relationships = StatusRelationshipsPresenter.new(target_statuses_from_notifications, current_user&.account_id, batch_flags: @notification_page_direct)
      @presenter = GroupedNotificationsPresenter.new(@grouped_notifications, expand_accounts: expand_accounts_param)

      unless @notification_page_direct
        @presenter.accounts.each do |account|
          account.account_stat if account.respond_to?(:account_stat)
          account.user&.role if account.respond_to?(:user)
        end
      end
    end

    if @notification_page_direct
      HomeStatusPage.preload_render_quote_accounts(target_statuses_from_notifications)
      report_collection_ids = GroupedNotificationPage.preload_render_reports(@notifications)
    end

    MastodonOTELTracer.in_span('Api::V2::NotificationsController#index rendering') do |span|
      statuses = @grouped_notifications.filter_map { |group| group.target_status&.id }

      span.add_attributes(
        'app.notification_grouping.count' => @grouped_notifications.size,
        'app.notification_grouping.account.count' => @presenter.accounts.size,
        'app.notification_grouping.partial_account.count' => @presenter.partial_accounts.size,
        'app.notification_grouping.status.count' => statuses.size,
        'app.notification_grouping.status.unique_count' => statuses.uniq.size,
        'app.notification_grouping.expand_accounts_param' => expand_accounts_param
      )

      render json: @presenter, serializer: REST::DedupNotificationGroupSerializer, relationships: @relationships,
             expand_accounts: expand_accounts_param, supported_notification_types: params[:supported_types],
             home_status_page: @notification_page_direct, everyone_role_loader: notification_everyone_role_loader,
             report_collection_ids:, poll_read_source: (GroupedNotificationPollReads if @notification_page_direct)
    end
  end

  def unread_count
    limit = limit_param(DEFAULT_NOTIFICATIONS_COUNT_LIMIT, MAX_NOTIFICATIONS_COUNT_LIMIT)
    if @native_unread_auth && NativePolledRead.grouped_unread_connection?(current_account)
      # Stock reads the marker before counting. Keep the two snapshots rather
      # than folding the marker into the recursive query.
      marker = NativePolledRead.grouped_unread_marker(current_user.id)
      if marker
        count = NativePolledRead.grouped_unread(current_account.id, marker.first, limit:)
        return render json: { count: count.nil? ? stock_unread_count(limit, marker.first) : count }
      end
    end

    payload = native_polled_read(:v2_unread, %w(include_filtered types exclude_types limit grouped_types)) do
      options = browserable_params.to_h.symbolize_keys
      options[:grouped_types] = params[:grouped_types]
      NativePolledRead.unread(current_user, params: options, limit:, grouped: true, include_filtered: !!truthy_param?(:include_filtered))
    end
    return render json: payload if payload

    with_read_replica do
      notifications = browserable_account_notifications
      marker = NativeMarker.notification_last_read_id(current_user)
      render json: { count: stock_unread_count(limit, marker, notifications:) }
    end
  end

  def show
    @notification = current_account.notifications.without_suspended.by_group_key(params[:group_key]).take!
    presenter = GroupedNotificationsPresenter.new(NotificationGroup.from_notifications([@notification]))
    render json: presenter, serializer: REST::DedupNotificationGroupSerializer, supported_notification_types: params[:supported_types]
  end

  def clear
    current_account.notifications.delete_all
    render_empty
  end

  def dismiss
    key = @native_group_dismiss_key
    if key&.start_with?('ungrouped-') && (selected = NativeNotificationDismiss.find(current_account, key.delete_prefix('ungrouped-').to_i))
      # Rails destroy_all calls destroy, not destroy!, and a missing row is
      # intentionally a successful no-op. For real groups keep Rails' row
      # enumeration order and one destroy transaction per notification.
      selected.first&.destroy
    else
      current_account.notifications.by_group_key(params[:group_key]).destroy_all
    end
    render_empty
  end

  private

  def stock_unread_count(limit, marker, notifications: browserable_account_notifications)
    notifications.paginate_groups_by_min_id(limit, min_id: marker, grouped_types: params[:grouped_types]).count
  end

  def doorkeeper_token
    return @doorkeeper_token if @native_unread_auth || @native_group_dismiss_key || @native_clear_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    case action_name
    when 'unread_count'
      return super unless NativeApiAuth.grouped_unread_request?(request)
    when 'dismiss'
      key = NativeGroupNotificationDismiss.request_key(request)
      return super unless key
    when 'clear'
      return super unless NativeApiAuth.notification_clear_request?(request)
    else
      return super
    end

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_group_dismiss_key = key
    @native_unread_auth = action_name == 'unread_count'
    @native_clear_auth = action_name == 'clear'
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless (@native_unread_auth || @native_group_dismiss_key || @native_clear_auth) && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def native_notifications_params?
    return false unless (params.keys - NATIVE_INDEX_PARAMS).empty?
    return false unless [nil, 'json'].include?(params[:format]) && [nil, 'full', 'partial_avatars'].include?(params[:expand_accounts])
    return false unless params[:include_filtered].nil? || params[:include_filtered].is_a?(String)
    return false unless NATIVE_ARRAY_PARAMS.all? { |key| params[key].nil? || (params[key].is_a?(Array) && params[key].all?(String)) }

    NATIVE_CURSOR_PARAMS.all? do |key|
      value = params[key]
      value.nil? || (value.is_a?(String) && value.match?(/\A-?\d{1,19}\z/) && value.to_i.between?(-(2**63), (2**63) - 1))
    end
  end

  def show_native_notifications
    return unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :notifications) do |event|
      # qsql's Rails source uses the base connection, not the selected replica.
      reason = if replica_enabled?
                 :read_replica
               elsif !native_notifications_params?
                 :unsupported_params
               else
                 load_native_notifications
               end
      event[:path] = reason ? :fallback : :native
      event[:reason] = reason || :supported
      reason.nil?
    end
  end

  def load_native_notifications
    page = NativeNotifications.new(
      current_account.id,
      limit: limit_param(DEFAULT_NOTIFICATIONS_LIMIT),
      max_id: params[:max_id]&.to_i,
      min_id: params[:min_id]&.to_i,
      since_id: params[:since_id]&.to_i,
      partial_avatars: expand_accounts_param == 'partial_avatars',
      include_filtered: truthy_param?(:include_filtered),
      types: params[:types],
      exclude_types: params[:exclude_types],
      grouped_types: params[:grouped_types],
      supported_types: params[:supported_types]
    )
    return page.fallback_reason unless with_read_replica { page.load }

    @notifications = page.notifications
    render json: page.json
    nil
  end

  def notification_everyone_role_loader
    return unless @notification_page_direct

    -> { @notification_everyone_role ||= NativeApiAuth.everyone_role }
  end

  def load_notifications
    MastodonOTELTracer.in_span('Api::V2::NotificationsController#load_notifications') do
      notifications = load_notification_page

      unless @notification_page_direct
        Notification.preload_cache_collection_target_statuses(notifications) do |target_statuses|
          preload_collection(target_statuses, Status)
        end
      end
      notifications
    end
  end

  def load_notification_page
    limit = limit_param(DEFAULT_NOTIFICATIONS_LIMIT)
    cursors = params.slice(:max_id, :since_id, :min_id, :grouped_types).permit(:max_id, :since_id, :min_id, grouped_types: [])
    filters = browserable_params
    page = GroupedNotificationPage.new(current_account.id, limit:, filters:, cursors:, include_filtered: truthy_param?(:include_filtered))
    if page.supported?
      @notification_page_direct = true
      return page.load
    end

    browserable_account_notifications.includes(from_account: [:account_stat, :user]).to_a_grouped_paginated_by_id(limit, cursors)
  end

  def load_grouped_notifications
    return [] if @notifications.empty?

    MastodonOTELTracer.in_span('Api::V2::NotificationsController#load_grouped_notifications') do
      pagination_range = (@notifications.last.id)..@notifications.first.id

      # If the page is incomplete, we know we are on the last page
      if incomplete_page?
        if paginating_up?
          pagination_range = @notifications.last.id...(params[:max_id]&.to_i)
        else
          range_start = params[:since_id]&.to_i
          range_start += 1 unless range_start.nil?
          pagination_range = range_start..(@notifications.first.id)
        end
      end

      NotificationGroup.from_notifications(@notifications, pagination_range: pagination_range, grouped_types: params[:grouped_types], direct: true)
    end
  end

  def incomplete_page?
    @notifications.size < limit_param(DEFAULT_NOTIFICATIONS_LIMIT)
  end

  def paginating_up?
    params[:min_id].present?
  end

  def browserable_account_notifications
    current_account.notifications.without_suspended.browserable(
      types: Array(browserable_params[:types]),
      exclude_types: Array(browserable_params[:exclude_types]),
      include_filtered: truthy_param?(:include_filtered)
    )
  end

  def target_statuses_from_notifications
    @notifications.filter_map(&:target_status)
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
