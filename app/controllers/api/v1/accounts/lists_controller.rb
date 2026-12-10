# frozen_string_literal: true

class Api::V1::Accounts::ListsController < Api::V1::Accounts::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:lists' }
  before_action :require_user!
  before_action :set_account

  def index
    @lists ||= @account.suspended? ? [] : Lists::List.owned_with_member(current_user.account_id, @account.id)
    render json: @lists, each_serializer: REST::ListSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_list_target_id
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    id = NativeAccountLists.request_id(request)
    return super unless id

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_list_target_id = id
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_list_target_id && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_account
    @lists = NativeAccountLists.load(current_user.account_id, @native_list_target_id) if @native_list_target_id
    super unless @lists
  end
end
