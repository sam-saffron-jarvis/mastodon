# frozen_string_literal: true

class Settings::ApplicationsController < Settings::BaseController
  before_action :set_application, only: [:show, :update, :destroy, :regenerate]

  def index
    @applications = Doorkeeper::Application.owned_page(current_user.id, page: params[:page])
  end

  def show
    set_access_token
  end

  def new
    @application = Doorkeeper::Application.new(
      redirect_uri: Doorkeeper.configuration.native_redirect_uri,
      scopes: 'profile'
    )
  end

  def create
    @application = Doorkeeper::Application.new(application_params.merge(owner: current_user))

    if @application.save
      redirect_to settings_applications_path, notice: I18n.t('applications.created')
    else
      render :new
    end
  end

  def update
    if @application.update(application_params)
      if @application.scopes_previously_changed?
        rotate_access_token
        redirect_to settings_application_path(@application), notice: I18n.t('applications.token_regenerated')
      else
        redirect_to settings_application_path(@application), notice: I18n.t('generic.changes_saved_msg')
      end
    else
      set_access_token
      render :show
    end
  end

  def destroy
    @application.destroy
    redirect_to settings_applications_path, notice: I18n.t('applications.destroyed')
  end

  def regenerate
    rotate_access_token

    redirect_to settings_application_path(@application), notice: I18n.t('applications.token_regenerated')
  end

  private

  def set_application
    @application = Doorkeeper::Application.find_owned!(current_user.id, params[:id])
  end

  def set_access_token
    @access_token_value = UserSecurity::DeveloperAppToken.display_value(@application, owner_id: current_user.id)
  end

  def rotate_access_token
    UserSecurity::DeveloperAppToken.rotate(@application, owner_id: current_user.id)
  end

  def application_params
    params.expect(doorkeeper_application: [:name, :redirect_uri, :website, scopes: []])
  end
end
