# frozen_string_literal: true

class Api::V1::Accounts::NotesController < Api::V1::Accounts::BaseController
  include Authorization

  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }
  before_action :require_user!
  before_action :set_account

  def create
    AccountNote.write_private_comment!(account: current_account, target_account: @account, comment: params[:comment])
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  private

  def relationships_presenter
    AccountRelationshipsPresenter.new([@account], current_user.account_id)
  end
end
