# frozen_string_literal: true

class Api::V1::Accounts::FamiliarFollowersController < Api::BaseController
  before_action -> { doorkeeper_authorize! :read, :'read:follows' }
  before_action :require_user!

  def index
    presenter = FamiliarFollowersPresenter.for_ids(account_ids, current_user.account_id)
    render json: presenter.accounts, each_serializer: REST::FamiliarFollowersSerializer
  end

  private

  def account_ids
    Array(params[:id]).filter_map { |id| Account.cast_id(id.to_i) }
  end
end
