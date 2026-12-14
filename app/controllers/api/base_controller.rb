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

    @current_user ||= @native_api_auth_lookup ? @native_api_auth_lookup.owner : find_bearer_owner(token)
  end

  def find_bearer_owner(token)
    User.find(token.resource_owner_id)
  end

  def current_user
    current_resource_owner || super
  rescue Mastodon::Persistence::RecordNotFound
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

  def canonical_account_show_request?
    # Share only the request shape between authorization and rendering. Each
    # phase still checks the current connection and transaction state.
    return @canonical_account_show_request if defined?(@canonical_account_show_request)

    @canonical_account_show_request = NativeApiAuth.account_show_request?(request)
  end

  def doorkeeper_token
    return @doorkeeper_token if @memoized_follow_bearer_miss

    traced = request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'
    status_create = controller_path == 'api/v1/statuses' && action_name == 'create' && NativeApiAuth.status_creation_request?(request)
    account_follow = controller_path == 'api/v1/accounts' && action_name == 'follow' && NativeApiAuth.account_follow_request?(request)
    direct = case controller_path
             when 'api/v1/statuses' then status_create
             when 'api/v1/timelines/home' then NativeApiAuth.home_request?(request)
             when 'api/v2/notifications' then NativeApiAuth.grouped_notifications_request?(request)
             when 'api/v1/statuses/contexts' then NativeApiAuth.context_request?(request)
             when 'api/v1/accounts' then account_follow || (action_name == 'show' && canonical_account_show_request? && NativeApiAuth.account_show_connection?)
             when 'api/v1/accounts/relationships' then canonical_account_relationships_request? && NativeApiAuth.account_relationships_connection?
             when 'api/v1/accounts/statuses' then NativeApiAuth.account_statuses_request?(request)
             when 'api/v1/timelines/public' then NativeApiAuth.public_timeline_request?(request)
             when 'api/v1/timelines/tag' then NativeApiAuth.tag_timeline_request?(request)
             end
    return super unless traced || direct
    return @doorkeeper_token if defined?(@doorkeeper_token)

    snapshot = NativeApiAuth.request_snapshot(request) if direct
    if snapshot
      if traced
        return ActiveSupport::Notifications.instrument('native.api_auth', path: :native) { load_request_snapshot(snapshot, direct:, status_create:, account_follow:) }
      end

      return load_request_snapshot(snapshot, direct:, status_create:, account_follow:)
    end

    # Keep existing direct-reader fallbacks for contexts that could not share
    # the middleware snapshot, including scoped or replica connections.
    if (!request.get? && !status_create && !account_follow) || request.get_header('HTTP_COOKIE').present? || (!direct && replica_enabled?) || !NativeApiAuth.supported_configuration?
      return traced ? fallback_to_doorkeeper(:unsupported_request) { super } : super
    end

    credential = Doorkeeper::OAuth::Token.from_request(request, *NativeApiAuth::TOKEN_METHODS)
    return @doorkeeper_token = nil if credential.nil? && !traced
    unless NativeApiAuth.supported_token?(credential)
      return traced ? fallback_to_doorkeeper(:unsupported_credential) { super } : super
    end

    load_application = controller_path == 'api/v1/apps/credentials'
    unless NativeApiAuth.supported_connection?(load_application:)
      return traced ? fallback_to_doorkeeper(:unsupported_connection) { super } : super
    end

    if traced
      ActiveSupport::Notifications.instrument('native.api_auth', path: :native) { load_native_token(credential, load_application:, direct:, status_create:, account_follow:) }
    else
      load_native_token(credential, load_application:, direct:, status_create:, account_follow:)
    end
  end

  def load_request_snapshot(snapshot, direct:, status_create:, account_follow:)
    if account_follow && snapshot.missing?
      # The cache and credential checks already accepted this miss. Like
      # Doorkeeper, memoize nil for this request; there is no owner to load.
      @memoized_follow_bearer_miss = true
      return @doorkeeper_token = nil
    end

    @native_api_auth_lookup = snapshot.lookup(status_create:, stock_everyone_fallback: account_follow)
    @direct_api_auth = direct
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def load_native_token(credential, load_application:, direct:, status_create:, account_follow:)
    @native_api_auth_lookup = NativeApiAuth.lookup(credential, load_application:, direct:, status_create:, stock_everyone_fallback: account_follow)
    @direct_api_auth = direct
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def fallback_to_doorkeeper(reason, &block)
    ActiveSupport::Notifications.instrument('native.api_auth', path: :fallback, reason:, &block)
  end

  def respond_with_error(code)
    render json: { error: Rack::Utils::HTTP_STATUS_CODES[code] }, status: code
  end
end
