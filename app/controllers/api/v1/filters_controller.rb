# frozen_string_literal: true

class Api::V1::FiltersController < Api::BaseController
  include DeprecationConcern

  deprecate_api '2022-11-14'

  before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: [:index, :show]
  before_action :require_user!
  before_action :set_filters, only: :index
  before_action :set_filter, only: :show

  def index
    render json: @filters, each_serializer: REST::V1::FilterSerializer
  end

  def show
    render json: @filter, serializer: REST::V1::FilterSerializer
  end

  def create
    @filter = filter_repository.create_legacy!(filter_params, keyword_params)

    render json: @filter, serializer: REST::V1::FilterSerializer
  end

  def update
    @filter = filter_repository.update_legacy!(params[:id], filter_params, keyword_params)

    render json: @filter, serializer: REST::V1::FilterSerializer
  end

  def destroy
    filter_repository.destroy_keyword!(params[:id])
    render_empty
  end

  private

  def set_filters
    @filters = filter_repository.legacy_keywords
  end

  def set_filter
    @filter = filter_repository.legacy_keyword(params[:id])
  end

  def filter_repository
    @filter_repository ||= FilterRepository.new(current_account)
  end

  def resource_params
    params.permit(:phrase, :expires_in, :irreversible, :whole_word, context: [])
  end

  def filter_params
    resource_params.slice(:phrase, :expires_in, :irreversible, :context)
  end

  def keyword_params
    resource_params.slice(:phrase, :whole_word)
  end
end
