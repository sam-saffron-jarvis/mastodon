# frozen_string_literal: true

class Api::V2::Filters::StatusesController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: [:index, :show]
  before_action :require_user!

  before_action :set_status_filters, only: :index
  before_action :set_status_filter, only: :show

  def index
    render json: @status_filters, each_serializer: REST::FilterStatusSerializer
  end

  def show
    render json: @status_filter, serializer: REST::FilterStatusSerializer
  end

  def create
    @status_filter = filter_repository.create_status_rule!(params[:filter_id], resource_params)

    render json: @status_filter, serializer: REST::FilterStatusSerializer
  end

  def destroy
    filter_repository.destroy_status_rule!(params[:id])
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_filter_status_auth
    return super if action_name != 'create' || defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request) || !NativeFilterStatus.request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_filter_status_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_filter_status_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_status_filters
    @status_filters = filter_repository.status_rules(params[:filter_id])
  end

  def set_status_filter
    @status_filter = filter_repository.status_rule(params[:id])
  end

  def filter_repository
    @filter_repository ||= FilterRepository.new(current_account)
  end

  def resource_params
    params.permit(:status_id)
  end
end
