# frozen_string_literal: true

class Api::V1::Accounts::NotesController < Api::V1::Accounts::BaseController
  include Authorization
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }
  before_action :require_user!
  before_action :set_account

  def create
    written = !Mastodon::QsqlRuntime.ar_free? && native_write(:account_note) { NativeGraphWrite.new(current_account).note(@account, params[:comment]) }
    AccountNote.write_private_comment!(account: current_account, target_account: @account, comment: params[:comment]) unless written
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  private

  def relationships_presenter
    AccountRelationshipsPresenter.new([@account], current_user.account_id)
  end
end
