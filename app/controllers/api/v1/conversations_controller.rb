# frozen_string_literal: true

class Api::V1::ConversationsController < Api::BaseController
  LIMIT = 20

  PRELOAD = {
    account: [:account_stat, { user: :role }],
    last_status: [
      :media_attachments,
      :status_stat,
      :tags,
      {
        preview_cards_status: { preview_card: { author_account: [:account_stat, { user: :role }] } },
        active_mentions: :account,
        account: [:account_stat, { user: :role }],
      },
    ],
  }.freeze
  private_constant :PRELOAD

  before_action -> { doorkeeper_authorize! :read, :'read:statuses' }, only: :index
  before_action -> { doorkeeper_authorize! :write, :'write:conversations' }, except: :index
  before_action :require_user!
  before_action :set_conversation, except: :index
  after_action :insert_pagination_headers, only: :index

  def index
    @conversations = paginated_conversations
    render json: @conversations, each_serializer: REST::ConversationSerializer, relationships: StatusRelationshipsPresenter.new(@conversations.map(&:last_status), current_user&.account_id)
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
    if @native_conversation_auth
      selected = NativeConversationRead.find(current_account, params[:id].to_i)
      if selected
        @conversation = selected.first || raise(Mastodon::Persistence::RecordNotFound)
        return
      end
    end

    @conversation = AccountConversation.where(account: current_account).find(params[:id])
  end

  def doorkeeper_token
    return @doorkeeper_token if @native_conversation_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)

    case action_name
    when 'read'
      return super unless NativeConversationRead.request?(request)
    when 'index'
      return super unless NativeConversationIndex.request?(request)
    else
      return super
    end

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_conversation_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_conversation_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def paginated_conversations
    limit = limit_param(LIMIT)
    cursors = params_slice(:max_id, :since_id, :min_id)
    if @native_conversation_auth && (rows = NativeConversationIndex.page(current_account, limit, cursors))
      ActiveRecord::Associations::Preloader.new(records: rows, associations: PRELOAD).call
      rows.reverse! if cursors[:min_id]
      return AccountConversation.preload_participants(rows)
    end

    AccountConversation.where(account: current_account).includes(PRELOAD).to_a_paginated_by_id(limit, cursors)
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
    @conversations.size == limit_param(LIMIT)
  end
end
