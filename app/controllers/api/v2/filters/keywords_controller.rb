# frozen_string_literal: true

class Api::V2::Filters::KeywordsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:filters' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:filters' }, except: [:index, :show]
  before_action :require_user!

  before_action :set_keywords, only: :index
  before_action :set_keyword, only: :show

  def index
    render json: @keywords, each_serializer: REST::FilterKeywordSerializer
  end

  def show
    render json: @keyword, serializer: REST::FilterKeywordSerializer
  end

  def create
    @keyword = filter_repository.create_keyword!(params[:filter_id], resource_params)

    render json: @keyword, serializer: REST::FilterKeywordSerializer
  end

  def update
    @keyword = filter_repository.update_keyword!(params[:id], resource_params)

    render json: @keyword, serializer: REST::FilterKeywordSerializer
  end

  def destroy
    filter_repository.destroy_keyword!(params[:id])
    render_empty
  end

  private

  def set_keywords
    @keywords = filter_repository.keywords(params[:filter_id])
  end

  def set_keyword
    @keyword = filter_repository.keyword(params[:id])
  end

  def filter_repository
    @filter_repository ||= FilterRepository.new(current_account)
  end

  def resource_params
    params.permit(:keyword, :whole_word)
  end
end
