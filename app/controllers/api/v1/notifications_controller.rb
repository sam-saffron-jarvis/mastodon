# frozen_string_literal: true

class Api::V1::NotificationsController < Api::BaseController
  include Api::NativePolledRead
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, except: [:clear, :dismiss]
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: [:clear, :dismiss]
  before_action :require_user!
  after_action :insert_pagination_headers, only: :index

  DEFAULT_NOTIFICATIONS_LIMIT = 40
  DEFAULT_NOTIFICATIONS_COUNT_LIMIT = 100
  MAX_NOTIFICATIONS_COUNT_LIMIT = 1_000

  def index
    with_read_replica do
      @notifications = load_notifications
      @relationships = StatusRelationshipsPresenter.new(target_statuses_from_notifications, current_user&.account_id)
    end

    render json: @notifications, each_serializer: REST::NotificationSerializer, relationships: @relationships, supported_notification_types: params[:supported_types]
  end

  def unread_count
    limit = limit_param(DEFAULT_NOTIFICATIONS_COUNT_LIMIT, MAX_NOTIFICATIONS_COUNT_LIMIT)
    payload = native_polled_read(:v1_unread, %w(include_filtered types exclude_types limit account_id)) do
      options = browserable_params.to_h.symbolize_keys
      NativePolledRead.unread(current_user, params: options, limit:, grouped: false, include_filtered: !!truthy_param?(:include_filtered))
    end
    return render json: payload if payload

    with_read_replica do
      render json: { count: browserable_account_notifications.paginate_by_min_id(limit, NativeMarker.notification_last_read_id(current_user)).count }
    end
  end

  def show
    @notification = current_account.notifications.without_suspended.find(params[:id])
    render json: @notification, serializer: REST::NotificationSerializer, supported_notification_types: params[:supported_types]
  end

  def clear
    deleted = native_write(:notification_clear) do
      # Stock uses delete_all here, deliberately without per-row destroy callbacks.
      Qsql.with { |db| NativeNotificationClearQueries::DeleteAll.call(db, account_id: current_account.id) }
    end
    current_account.notifications.delete_all unless deleted
    render_empty
  end

  def dismiss
    if @native_notification_dismiss_id && (selected = NativeNotificationDismiss.find(current_account, @native_notification_dismiss_id))
      notification = selected.first || raise(Mastodon::Persistence::RecordNotFound)
      notification.destroy!
    else
      dismissed = native_write(:notification_dismiss) { NativeNotificationDismiss.call(current_account.id, params[:id]) }
      current_account.notifications.find(params[:id]).destroy! unless dismissed
    end
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_notification_dismiss_id || @native_notification_clear_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    case action_name
    when 'dismiss'
      id = NativeNotificationDismiss.request_id(request)
      return super unless id
    when 'clear'
      return super unless NativeApiAuth.notification_clear_request?(request)
    else
      return super
    end

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_notification_dismiss_id = id
    @native_notification_clear_auth = id.nil?
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless (@native_notification_dismiss_id || @native_notification_clear_auth) && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def load_notifications
    notifications = browserable_account_notifications.includes(from_account: [:account_stat, :user]).to_a_paginated_by_id(
      limit_param(DEFAULT_NOTIFICATIONS_LIMIT),
      params_slice(:max_id, :since_id, :min_id)
    )

    Notification.preload_cache_collection_target_statuses(notifications) do |target_statuses|
      preload_collection(target_statuses, Status)
    end
  end

  def browserable_account_notifications
    current_account.notifications.without_suspended.browserable(
      types: Array(browserable_params[:types]),
      exclude_types: Array(browserable_params[:exclude_types]),
      from_account_id: browserable_params[:account_id],
      include_filtered: truthy_param?(:include_filtered)
    )
  end

  def target_statuses_from_notifications
    @notifications.reject { |notification| notification.target_status.nil? }.map(&:target_status)
  end

  def next_path
    api_v1_notifications_url pagination_params(max_id: pagination_max_id) unless @notifications.empty?
  end

  def prev_path
    api_v1_notifications_url pagination_params(min_id: pagination_since_id) unless @notifications.empty?
  end

  def pagination_collection
    @notifications
  end

  def browserable_params
    params.permit(:account_id, :include_filtered, types: [], exclude_types: [])
  end

  def pagination_params(core_params)
    params.slice(:limit, :account_id, :types, :exclude_types, :include_filtered, :supported_types)
      .permit(:limit, :account_id, :include_filtered, types: [], exclude_types: [], supported_types: [])
      .merge(core_params)
  end
end
