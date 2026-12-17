# frozen_string_literal: true

class Api::V1::ConversationsController < Api::BaseController
  LIMIT = 20

  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: :index
  before_action -> { doorkeeper_authorize! :write, :'write:conversations' }, except: :index
  before_action :require_user!
  before_action :set_conversation, except: :index
  after_action :insert_pagination_headers, only: :index

  def index
    cursors = params_slice(:max_id, :since_id, :min_id).to_h.symbolize_keys
    @conversations = AccountConversation.owned_page(current_account, limit: limit_param(LIMIT), **cursors)
    AccountConversations::Payload.preload(@conversations, current_account)
    render json: @conversations, each_serializer: REST::ConversationSerializer,
           relationships: StatusRelationshipsPresenter.new(@conversations.filter_map(&:last_status), current_user.account_id, batch_flags: true)
  end

  def read
    @conversation.update!(unread: false)
    render json: @conversation, serializer: REST::ConversationSerializer
  end

  def unread
    @conversation.update!(unread: true)
    render json: @conversation, serializer: REST::ConversationSerializer
  end

  def destroy
    @conversation.destroy!
    render_empty
  end

  private

  def set_conversation
    @conversation = AccountConversation.find_owned!(current_account.id, params[:id]).preload_account(current_account)
  end

  def next_path
    api_v1_conversations_url pagination_params(max_id: pagination_max_id) if records_continue?
  end

  def prev_path
    api_v1_conversations_url pagination_params(min_id: pagination_since_id) unless @conversations.empty?
  end

  def pagination_max_id
    @conversations.last.last_status_id
  end

  def pagination_since_id
    @conversations.first.last_status_id
  end

  def records_continue?
    @conversations.any? && @conversations.size == limit_param(LIMIT)
  end
end
