# frozen_string_literal: true

class Api::V1::ListsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:lists' }, only: [:index, :show]
  before_action -> { doorkeeper_authorize! :write, :'write:lists' }, except: [:index, :show]

  before_action :require_user!
  before_action :set_list, only: :update

  def index
    @lists = ListQueries.db { |db| ListQueries::OwnedSummaries.call(db, account_id: current_user.account_id) }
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

  def set_list
    @list = Lists::List.find_owned!(current_user.account_id, params[:id])
    @list.account = current_account
  end

  def list_params
    params.permit(:title, :replies_policy, :exclusive)
  end
end
