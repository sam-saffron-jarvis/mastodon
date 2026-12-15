# frozen_string_literal: true

class Admin::Announcements::PreviewsController < Admin::BaseController
  before_action :set_announcement

  def show
    authorize @announcement, :distribute?
    @user_count = Announcements::Distribution.recipient_count
  end

  private

  def set_announcement
    @announcement = Announcement.find(params[:announcement_id])
  end
end
