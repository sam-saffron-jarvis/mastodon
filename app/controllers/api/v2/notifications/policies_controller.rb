# frozen_string_literal: true

class Api::V2::Notifications::PoliciesController < Api::BaseController
  include Api::NativeWebClientMetadataRead
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :show
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :update

  before_action :require_user!

  def show
    return if native_web_client_metadata_read(:notification_policy) { render_native_policy }

    set_policy
    render json: @policy, serializer: REST::NotificationPolicySerializer
  end

  def update
    policy = native_write(:notification_policy_update) do
      NativeNotificationPolicy.load(current_account.id) if valid_policy_enums?(resource_params)
    end
    if policy
      # Only batch the existing reads; assignment and persistence still go through Rails.
      policy.record.account = current_account if policy.record.new_record?
      policy.record.update!(resource_params)
      return render json: policy, serializer: REST::NotificationPolicySerializer
    end

    set_policy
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

  def valid_policy_enums?(attributes)
    attributes.each_pair { |name, value| NotificationPolicy.type_for_attribute(name).assert_valid_value(value) }
    true
  rescue ArgumentError
    # Only decide routing here; the stock update still raises the assignment error.
    false
  end

  def resource_params
    @resource_params ||= params.permit(
      :for_not_following,
      :for_not_followers,
      :for_new_accounts,
      :for_private_mentions,
      :for_limited_accounts,
      :for_bots
    )
  end
end
