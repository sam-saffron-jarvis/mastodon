# frozen_string_literal: true

class Api::V1::Statuses::MutesController < Api::V1::Statuses::BaseController
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:mutes' }
  before_action :require_user!
  before_action :set_conversation

  def create
    muted = native_write(:status_mute) { mute_conversation_natively if native_conversation_shape? }
    current_account.mute_conversation!(@conversation) unless muted
    @mutes_map = { @conversation.id => true }

    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    unmuted = native_write(:status_unmute) do
      Qsql.with { |db| NativeConversationMuteQueries::Unmute.call(db, account_id: current_account.id, conversation_id: @conversation.id) } if native_conversation_shape?
    end
    current_account.unmute_conversation!(@conversation) unless unmuted
    @mutes_map = { @conversation.id => false }

    render json: @status, serializer: REST::StatusSerializer
  end

  private

  def native_conversation_shape?
    params[:status_id] == @status.id.to_s && [nil, 'json'].include?(params[:format]) &&
      request.query_parameters.empty? && request.request_parameters.empty?
  end

  def mute_conversation_natively
    id = Qsql.with { |db| NativeConversationMuteQueries::Mute.call(db, account_id: current_account.id, conversation_id: @conversation.id) }
    # A concurrently inserted row may not be visible to the statement snapshot.
    # Match create_or_find_by!'s conflict recovery, including a subsequent delete.
    id || current_account.conversation_mutes.find_by!(conversation: @conversation)
  rescue PG::ForeignKeyViolation => e
    raise ActiveRecord::InvalidForeignKey, e.message
  end

  def set_conversation
    @conversation = @status.conversation
    raise Mastodon::ValidationError if @conversation.nil?
  end
end
