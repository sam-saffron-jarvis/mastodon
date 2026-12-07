# frozen_string_literal: true

class Api::BaseController < ApplicationController
  DEFAULT_STATUSES_LIMIT = 20
  DEFAULT_ACCOUNTS_LIMIT = 40

  include Api::RateLimitHeaders
  include Api::AccessTokenTrackingConcern
  include Api::CachingConcern
  include Api::ContentSecurityPolicy
  include Api::ErrorHandling
  include Api::Pagination

  skip_before_action :require_functional!, unless: :limited_federation_mode?

  before_action :require_authenticated_user!, if: :disallow_unauthenticated_api_access?
  before_action :require_not_suspended!

  vary_by 'Authorization'

  protect_from_forgery with: :null_session

  def doorkeeper_unauthorized_render_options(error: nil)
    { json: { error: error.try(:description) || 'Not authorized' } }
  end

  def doorkeeper_forbidden_render_options(*)
    { json: { error: 'This action is outside the authorized scopes' } }
  end

  protected

  def limit_param(default_limit, max_limit = nil)
    return default_limit unless params[:limit]

    [params[:limit].to_i.abs, max_limit || (default_limit * 2)].min
  end

  def params_slice(*keys)
    params.slice(*keys).permit(*keys)
  end

  def current_resource_owner
    token = doorkeeper_token
    return unless token

    @current_user ||= @native_api_auth_lookup ? @native_api_auth_lookup.owner : User.find(token.resource_owner_id)
  end

  def current_user
    current_resource_owner || super
  rescue ActiveRecord::RecordNotFound
    nil
  end

  def require_client_credentials!
    render json: { error: 'This method requires an client credentials authentication' }, status: 403 if doorkeeper_token.resource_owner_id.present?
  end

  def require_authenticated_user!
    render json: { error: 'This method requires an authenticated user' }, status: 401 unless current_user
  end

  def require_not_suspended!
    render json: { error: 'Your login is currently disabled' }, status: 403 if current_user&.account&.unavailable?
  end

  def require_user!
    return render json: { error: 'This method requires an authenticated user' }, status: 422 unless current_user

    case current_user.nonfunctional_reason
    when nil
      update_user_sign_in
    when :pending_confirmation
      render json: { error: 'Your login is missing a confirmed e-mail address' }, status: 403
    when :pending_approval
      render json: { error: 'Your login is currently pending approval' }, status: 403
    else
      render json: { error: 'Your login is currently disabled' }, status: 403
    end
  end

  # Redefine `require_functional!` to properly output JSON instead of HTML redirects
  def require_functional!
    return if current_user.functional?

    require_user!
  end

  def render_empty
    render json: {}, status: 200
  end

  def authorize_if_got_token!(*scopes)
    doorkeeper_authorize!(*scopes) if doorkeeper_token
  end

  def disallow_unauthenticated_api_access?
    ENV['DISALLOW_UNAUTHENTICATED_API_ACCESS'] == 'true' || Rails.configuration.x.mastodon.limited_federation_mode
  end

  private

  def doorkeeper_token
    return super unless request.headers['X-Qsql-Native-Auth'] == '1'
    return @doorkeeper_token if defined?(@doorkeeper_token)

    # Keep session, mutation and alternate connection/Doorkeeper paths on
    # stock. Rack::Attack still does its own lookup before the controller.
    if !request.get? || request.get_header('HTTP_COOKIE').present? || replica_enabled? ||
       ApplicationRecord.current_role != ActiveRecord::Base.current_role || !NativeApiAuth.supported_configuration?
      return ActiveSupport::Notifications.instrument('native.api_auth', path: :fallback, reason: :unsupported_request) { super }
    end

    credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
    unless NativeApiAuth.supported_token?(credential)
      return ActiveSupport::Notifications.instrument('native.api_auth', path: :fallback, reason: :unsupported_credential) { super }
    end

    ActiveSupport::Notifications.instrument('native.api_auth', path: :native) do
      @native_api_auth_lookup = NativeApiAuth.lookup(credential, load_application: controller_path == 'api/v1/apps/credentials')
      @doorkeeper_token = @native_api_auth_lookup.token
    end
  end

  def respond_with_error(code)
    render json: { error: Rack::Utils::HTTP_STATUS_CODES[code] }, status: code
  end
end
