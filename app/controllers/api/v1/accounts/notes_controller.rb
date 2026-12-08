# frozen_string_literal: true

class Api::V1::Accounts::NotesController < Api::V1::Accounts::BaseController
  include Authorization
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }
  before_action :require_user!
  before_action :set_account

  def create
    written = native_write(:account_note) { NativeGraphWrite.new(current_account).note(@account, params[:comment]) }
    write_note unless written
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  private

  def write_note
    if params[:comment].blank?
      current_account.account_notes.find_by(target_account: @account)&.destroy
    else
      @note = current_account.account_notes.find_or_initialize_by(target_account: @account)
      @note.comment = params[:comment]
      @note.save! if @note.changed?
    end
  end

  def relationships_presenter
    AccountRelationshipsPresenter.new([@account], current_user.account_id)
  end
end
