# frozen_string_literal: true

class Api::V2::Notifications::PoliciesController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :show
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :update

  before_action :require_user!
  before_action :set_policy, only: :update

  def show
    return if native_web_client_metadata_read(:notification_policy) { render_native_policy }

    set_policy
    render json: @policy, serializer: REST::NotificationPolicySerializer
  end

  def update
    @policy.update!(resource_params)
    render json: @policy, serializer: REST::NotificationPolicySerializer
  end

  private

  def render_native_policy
    return :unsupported_params unless request.fullpath == '/api/v2/notifications/policy'

    render json: NativeNotificationPolicy.load(current_user.account_id), serializer: REST::NotificationPolicySerializer
    nil
  end

  def set_policy
    @policy = NotificationPolicy.find_or_initialize_by(account: current_account)

    with_read_replica do
      @policy.summarize!
    end
  end

  def resource_params
    params.permit(
      :for_not_following,
      :for_not_followers,
      :for_new_accounts,
      :for_private_mentions,
      :for_limited_accounts,
      :for_bots
    )
  end
end
