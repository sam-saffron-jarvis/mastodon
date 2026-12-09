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
