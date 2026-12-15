# frozen_string_literal: true

class Api::V1::AnnouncementsController < Api::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: :dismiss
  before_action :require_user!
  before_action :set_announcement, except: :index

  def index
    page = Announcements::Page.load(current_account.id)
    render json: page.announcements, each_serializer: REST::AnnouncementSerializer,
           announcement_muted_ids: page.muted_ids, announcement_reactions: page.reactions
  end

  def dismiss
    AnnouncementMutes.dismiss!(account_id: current_account.id, announcement_id: @announcement.id)
    render_empty
  end

  private

  def set_announcement
    @announcement = Announcement.find_published!(params[:id])
  end
end
