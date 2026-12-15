# frozen_string_literal: true

class Api::V1::Accounts::ListsController < Api::V1::Accounts::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:lists' }
  before_action :require_user!

  def index
    lists = Lists::List.owned_with_visible_member(current_user.account_id, params[:account_id])
    render json: lists, each_serializer: REST::ListSerializer
  end
end
