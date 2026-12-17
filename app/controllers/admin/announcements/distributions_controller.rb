# frozen_string_literal: true

class Admin::Announcements::DistributionsController < Admin::BaseController
  before_action :set_announcement

  def create
    authorize @announcement, :distribute?
    Announcements::Distribution.enqueue!(@announcement.id)
    redirect_to admin_announcements_path
  end

  private

  def set_announcement
    @announcement = Announcement.find(params[:announcement_id])
  end
end
