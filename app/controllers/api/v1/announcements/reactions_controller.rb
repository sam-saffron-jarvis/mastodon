# frozen_string_literal: true

class Api::V1::Announcements::ReactionsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:favourites' }
  before_action :require_feature_enabled!
  before_action :require_user!

  before_action :set_announcement
  before_action :set_reaction, except: :update

  def update
    AnnouncementReactions.create!(account_id: current_account.id, announcement_id: @announcement.id, name: params[:id])
    render_empty
  end

  def destroy
    AnnouncementReactions.destroy!(id: @reaction_id, announcement_id: @announcement.id, name: params[:id])
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_announcement_reaction_auth
    return super if action_name != 'update' || defined?(@doorkeeper_token)
    return super unless NativeApiAuth.request_snapshot_present?(request) && NativeApiAuth.announcement_reaction_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @native_announcement_reaction_auth = true
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_announcement_reaction_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def require_feature_enabled!
    render json: { error: 'Emoji reactions are currently not supported on this server' }, status: 400 if Rails.configuration.x.mastodon.disable_announcement_reactions
  end

  def set_reaction
    @reaction_id = AnnouncementReactions.find_id!(account_id: current_account.id, announcement_id: @announcement.id, name: params[:id])
  end

  def set_announcement
    @announcement = Announcement.published.find(params[:announcement_id])
  end
end
