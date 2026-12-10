# frozen_string_literal: true

class Api::V2::FiltersController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: [:index, :show]
  before_action :require_user!
  before_action :set_filters, only: :index
  before_action :set_filter, only: :show

  def index
    render json: @filters, each_serializer: REST::FilterSerializer, rules_requested: true
  end

  def show
    render json: @filter, serializer: REST::FilterSerializer, rules_requested: true
  end

  def create
    @filter = filter_repository.create!(::Filters::Category.new(resource_params))

    render json: @filter, serializer: REST::FilterSerializer, rules_requested: true
  end

  def update
    @filter = filter_repository.update!(params[:id], resource_params)

    render json: @filter, serializer: REST::FilterSerializer, rules_requested: true
  end

  def destroy
    filter_repository.destroy!(params[:id])
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_filter_index_auth || @native_filter_creation_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    index = action_name == 'index'
    if index
      return super unless NativeApiAuth.filters_index_request?(request)
    else
      return super unless action_name == 'create' && NativeFilterCreation.request?(request)
    end

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_filter_index_auth = index
    @native_filter_creation_auth = !index
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless (@native_filter_index_auth || @native_filter_creation_auth) && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_filters
    @filters = filter_repository.categories(direct: @native_filter_index_auth)
  end

  def set_filter
    @filter = filter_repository.find(params[:id])
  end

  def filter_repository
    @filter_repository ||= FilterRepository.new(current_account)
  end

  def resource_params
    params.permit(:title, :expires_in, :filter_action, context: [], keywords_attributes: [:id, :keyword, :whole_word, :_destroy])
  end
end
