# frozen_string_literal: true

class Api::V1::FollowRequestsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :follow, :read, :'read:follows' }, only: :index
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:follows' }, except: :index
  before_action :require_user!
  after_action :insert_pagination_headers, only: :index

  def index
    page = NativeFollowRequests.load(current_account.id, limit: limit_param(DEFAULT_ACCOUNTS_LIMIT), max_id: params[:max_id], since_id: params[:since_id])
    @accounts = page.accounts
    @request_ids = page.request_ids
    render json: @accounts, each_serializer: REST::AccountSerializer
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
    api_v1_follow_requests_url pagination_params(since_id: pagination_since_id) unless @accounts.empty?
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
    @accounts.size == limit_param(DEFAULT_ACCOUNTS_LIMIT)
  end
end
