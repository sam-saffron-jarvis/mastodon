# frozen_string_literal: true

class Admin::AnnouncementsController < Admin::BaseController
  before_action :set_announcement, except: [:index, :new, :create]

  def index
    authorize :announcement, :index?
    page = Announcements::AdminPage.load(filters: filter_params, number: params[:page])
    @published_announcements_count = page.published_count
    @announcements = page.records
  end

  def new
    authorize :announcement, :create?

    @announcement = Announcement.new
  end

  def edit
    authorize :announcement, :update?
  end

  def create
    authorize :announcement, :create?

    @announcement = Announcement.new(resource_params)

    if manager.create
      redirect_to admin_announcements_path, notice: @announcement.published? ? I18n.t('admin.announcements.published_msg') : I18n.t('admin.announcements.scheduled_msg')
    else
      render :new
    end
  end

  def update
    authorize :announcement, :update?

    if manager.edit(resource_params)
      redirect_to admin_announcements_path, notice: I18n.t('admin.announcements.updated_msg')
    else
      render :edit
    end
  end

  def publish
    authorize :announcement, :update?
    manager.publish!
    redirect_to admin_announcements_path, notice: I18n.t('admin.announcements.published_msg')
  end

  def unpublish
    authorize :announcement, :update?
    manager.unpublish!
    redirect_to admin_announcements_path, notice: I18n.t('admin.announcements.unpublished_msg')
  end

  def destroy
    authorize :announcement, :destroy?
    manager.destroy!
    redirect_to admin_announcements_path, notice: I18n.t('admin.announcements.destroyed_msg')
  end

  private

  def manager
    Announcements::Manage.new(@announcement, actor_id: current_account.id)
  end

  def set_announcement
    @announcement = Announcement.find(params[:id])
  end

  def filter_params
    params.slice(*Announcements::AdminPage::FILTERS).permit(*Announcements::AdminPage::FILTERS)
  end

  def resource_params
    params
      .expect(announcement: [:text, :scheduled_at, :starts_at, :ends_at, :all_day])
  end
end
