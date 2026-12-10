# frozen_string_literal: true

class Api::V1::FollowRequestsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }, only: :index
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, except: :index
  before_action :require_user!
  after_action :insert_pagination_headers, only: :index

  def index
    limit = limit_param(DEFAULT_ACCOUNTS_LIMIT)
    if @native_follow_requests_auth && (page = NativeFollowRequests.render_default(current_account.id, limit:))
      @request_ids = page.request_ids
      return render json: page.accounts
    end

    page = NativeFollowRequests.load(current_account.id, limit:, max_id: params[:max_id], since_id: params[:since_id])
    @request_ids = page.request_ids
    render json: page.accounts, each_serializer: REST::AccountSerializer
  end

  def authorize
    AuthorizeFollowService.new.call(account, current_account)
    LocalNotificationWorker.perform_async(current_account.id, Follow.find_by(account: account, target_account: current_account).id, 'Follow', 'follow')
    render json: account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  def reject
    RejectFollowService.new.call(account, current_account)
    render json: account, serializer: REST::RelationshipSerializer, relationships: relationships
  end

  private

  def doorkeeper_token
    if action_name == 'authorize' || action_name == 'reject'
      write_request_token
      return @doorkeeper_token if @native_follow_request_write_auth

      return super
    end
    return super unless action_name == 'index'
    return @doorkeeper_token if @native_follow_requests_auth
    return super if defined?(@native_follow_requests_auth)

    @native_follow_requests_auth = false
    return super unless NativeApiAuth.follow_requests_request?(request) && (params.keys - %w(controller action)).empty?

    snapshot = NativeApiAuth.request_snapshot(request)
    return super unless snapshot

    @native_follow_requests_auth = true
    # Only the token follows the middleware cache. Resolve the owner when
    # the stock callbacks ask for it, including the lazy Everyone role.
    if request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'
      ActiveSupport::Notifications.instrument('native.api_auth', path: :native) { load_follow_requests_snapshot(snapshot) }
    else
      load_follow_requests_snapshot(snapshot)
    end
  end

  def write_request_token
    return @doorkeeper_token if defined?(@doorkeeper_token)
    return unless NativeApiAuth.request_snapshot_present?(request) && NativeApiAuth.follow_request_write_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return unless snapshot

    @native_follow_request_write_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def load_follow_requests_snapshot(snapshot)
    @native_api_auth_lookup = snapshot.lookup(lazy_everyone: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_follow_requests_auth || (@native_follow_request_write_auth && token.resource_owner_id)

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def account
    @account ||= Account.find(params[:id])
  end

  def relationships(**)
    AccountRelationshipsPresenter.new([account], current_user.account_id, **)
  end

  def next_path
    api_v1_follow_requests_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_follow_requests_url pagination_params(since_id: pagination_since_id) unless @request_ids.empty?
  end

  def pagination_max_id
    # Stock builds a next Link for LIMIT 0 and fails on the missing last account.
    raise NoMethodError.new("undefined method 'follow_requests' for nil", :follow_requests, [], receiver: nil) if @request_ids.empty?

    @request_ids.last
  end

  def pagination_since_id
    @request_ids.first
  end

  def records_continue?
    @request_ids.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
