# frozen_string_literal: true

class Api::V1::Statuses::MutesController < Api::V1::Statuses::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:mutes' }
  before_action :require_user!
  before_action :set_conversation

  def create
    current_account.mute_conversation!(@conversation)
    @mutes_map = { @conversation.id => true }

    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    current_account.unmute_conversation!(@conversation)
    @mutes_map = { @conversation.id => false }

    render json: @status, serializer: REST::StatusSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_status_mute_id
    return super unless action_name == 'create' && !defined?(@doorkeeper_token) && NativeApiAuth.request_snapshot_present?(request)

    id = NativeStatusMute.request_id(request)
    return super unless id

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_status_mute_id = id
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_status_mute_id && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_status
    return super unless @native_status_mute_id

    selected = NativeStatusMute.status(@native_status_mute_id)
    return super unless selected
    return not_found unless selected.first

    @status = selected.first
    authorize @status, :show?
  rescue ActiveRecord::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def set_conversation
    @conversation = @status.conversation
    raise Mastodon::ValidationError if @conversation.nil?
  end
end
