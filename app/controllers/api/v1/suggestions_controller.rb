# frozen_string_literal: true

class Api::V1::SuggestionsController < Api::BaseController
  include Authorization
  include DeprecationConcern

  deprecate_api '2021-05-16', only: [:index]

  before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: :index
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, except: :index
  before_action :require_user!
  before_action :set_suggestions

  def index
    render json: @suggestions.get(limit_param(DEFAULT_ACCOUNTS_LIMIT), params[:offset].to_i).map(&:account), each_serializer: REST::AccountSerializer
  end

  def destroy
    @suggestions.remove(params[:id])
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_suggestion_dismiss_auth
    return super if action_name != 'destroy' || defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.suggestion_dismiss_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_suggestion_dismiss_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_suggestion_dismiss_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_suggestions
    @suggestions = AccountSuggestions.new(current_account)
  end
end
