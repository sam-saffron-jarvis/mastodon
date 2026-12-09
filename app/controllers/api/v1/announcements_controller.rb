# frozen_string_literal: true

class Api::V1::AnnouncementsController < Api::BaseController
  include Api::NativeWebClientMetadataRead

  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: :dismiss
  before_action :require_user!
  before_action :set_announcement, except: :index

  def index
    return if native_web_client_metadata_read(:announcements) { render_native_announcements }

    render json: Announcement.published.chronological, each_serializer: REST::AnnouncementSerializer
  end

  def dismiss
    AnnouncementMutes.dismiss!(account_id: current_account.id, announcement_id: @announcement.id)
    render_empty
  end

  private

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
