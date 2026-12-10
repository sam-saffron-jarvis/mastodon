# frozen_string_literal: true

class Api::V1::AnnouncementsController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: :dismiss
  before_action :require_user!
  before_action :set_announcement, except: :index

  def index
    return if native_web_client_metadata_read(:announcements) { render_native_announcements }

    announcements = NativeAnnouncements.load_direct if @native_announcements_auth && @doorkeeper_token&.resource_owner_id
    source = NativeAnnouncements::SerializerSource if announcements
    render json: announcements || Announcement.published.chronological, each_serializer: REST::AnnouncementSerializer, announcement_read_source: source
  end

  def dismiss
    AnnouncementMutes.dismiss!(account_id: current_account.id, announcement_id: @announcement.id)
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_announcements_auth
    if action_name == 'dismiss'
      load_dismiss_snapshot
      return @doorkeeper_token if @native_announcements_auth

      return super
    end
    return super if action_name != 'index' || defined?(@doorkeeper_token)
    return super unless NativeApiAuth.announcements_request?(request) && request.path_parameters.except(:controller, :action).empty?

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    # Claim at Doorkeeper's ordinary token read, not in an earlier callback.
    # The token follows the Rack query cache; the owner is read on demand.
    # Index intentionally never calls doorkeeper_authorize!.
    @native_api_auth_lookup = snapshot.lookup(lazy_everyone: true)
    @native_announcements_auth = true
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def load_dismiss_snapshot
    return if defined?(@doorkeeper_token)
    return unless NativeApiAuth.request_snapshot_present?(request) && NativeApiAuth.announcement_dismiss_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return unless snapshot

    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @native_announcements_auth = true
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_announcements_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def render_native_announcements
    result = NativeAnnouncements.load(current_user.account_id)
    return result if result.is_a?(Symbol)

    render json: result.announcements, each_serializer: REST::AnnouncementSerializer,
           announcement_muted_ids: result.muted_ids, announcement_reactions: result.reactions
    nil
  end

  def set_announcement
    @announcement = Announcement.published.find(params[:id])
  end
end
