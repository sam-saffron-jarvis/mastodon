# frozen_string_literal: true

class Api::V2::Notifications::PoliciesController < Api::BaseController
  include Api::NativeWebClientMetadataRead
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :read, :'read:notifications' }, only: :show
  before_action -> { doorkeeper_authorize! :write, :'write:notifications' }, only: :update

  before_action :require_user!

  def show
    return if native_web_client_metadata_read(:notification_policy) { render_native_policy }

    if @native_policy_auth && (policy = NativeNotificationPolicy.load_direct(current_account))
      return render json: policy, serializer: REST::NotificationPolicySerializer
    end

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

  def doorkeeper_token
    return @doorkeeper_token if @native_policy_auth
    return super unless action_name == 'show' && !defined?(@doorkeeper_token) && NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeNotificationPolicy.browser_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_policy_auth = true
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_policy_auth && @current_user&.account

    NativeApiAuth.track_guarded_last_use(token, request)
  end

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
