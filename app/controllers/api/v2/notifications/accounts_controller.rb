# frozen_string_literal: true

class Api::V2::Notifications::AccountsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }
  before_action :require_user!
  after_action :insert_pagination_headers, only: :index

  def index
    @paginated_notifications, accounts = GroupedNotificationPage.accounts(
      current_account.id,
      params[:notification_group_key],
      limit: limit_param(DEFAULT_ACCOUNTS_LIMIT),
      max_id: params[:max_id],
      since_id: params[:since_id]
    )
    render json: accounts, each_serializer: REST::AccountSerializer
  end

  private

  def next_path
    api_v2_notification_accounts_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v2_notification_accounts_url pagination_params(min_id: pagination_since_id) unless @paginated_notifications.empty?
  end

  def pagination_collection
    @paginated_notifications
  end

  def records_continue?
    @paginated_notifications.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
