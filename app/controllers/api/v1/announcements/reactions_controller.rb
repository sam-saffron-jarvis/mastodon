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

  def require_feature_enabled!
    render json: { error: 'Emoji reactions are currently not supported on this server' }, status: 400 if Rails.configuration.x.mastodon.disable_announcement_reactions
  end

  def set_reaction
    @reaction_id = AnnouncementReactions.find_id!(account_id: current_account.id, announcement_id: @announcement.id, name: params[:id])
  end

  def set_announcement
    @announcement = Announcement.find_published!(params[:announcement_id])
  end
end
