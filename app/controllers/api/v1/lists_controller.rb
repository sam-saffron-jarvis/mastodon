# frozen_string_literal: true

class Api::V1::ListsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:lists' }, except: [:index, :show]

  before_action :require_user!
  before_action :set_list, only: :update

  def index
    account_id = current_user.account_id
    load = ->(db) { ListQueries::OwnedSummaries.call(db, account_id:) }
    @lists = HomeTimelineDatabase.read_status_creation(ApplicationRecord, &load) if @native_list_index_auth
    @lists ||= ListQueries.db(&load)
    render json: @lists, each_serializer: REST::ListSerializer
  end

  def show
    @list = Lists::List.find_owned!(current_user.account_id, params[:id])
    render json: @list, serializer: REST::ListSerializer
  end

  def create
    @list = Lists::List.create!(current_account, list_params)
    render json: @list, serializer: REST::ListSerializer
  end

  def update
    @list.update!(list_params)
    render json: @list, serializer: REST::ListSerializer
  end

  def destroy
    Lists::List.destroy_owned!(current_user.account_id, params[:id])
    render_empty
  end

  private

  def doorkeeper_token
    if action_name == 'show' || action_name == 'destroy'
      load_member_snapshot
      return @doorkeeper_token if @native_list_member_auth

      return super
    end

    if action_name == 'create' || action_name == 'update'
      load_editor_snapshot
      return @doorkeeper_token if @native_list_editor_auth

      return super
    end

    return @doorkeeper_token if @native_list_index_auth
    return super unless action_name == 'index' && !defined?(@doorkeeper_token) && NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.lists_index_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_list_index_auth = true
    @native_api_auth_lookup = snapshot.lookup
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def load_member_snapshot
    return if defined?(@doorkeeper_token)
    return unless NativeApiAuth.request_snapshot_present?(request) && NativeApiAuth.list_member_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return unless snapshot

    @native_list_member_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def load_editor_snapshot
    return if defined?(@doorkeeper_token)
    return unless NativeApiAuth.request_snapshot_present?(request) && NativeListEditor.request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return unless snapshot

    @native_list_editor_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless (@native_list_index_auth && @current_user&.account) || ((@native_list_member_auth || @native_list_editor_auth) && token.resource_owner_id)

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_list
    @list = Lists::List.find_owned!(current_user.account_id, params[:id])
    @list.account = current_account
  end

  def list_params
    params.permit(:title, :replies_policy, :exclusive)
  end
end
