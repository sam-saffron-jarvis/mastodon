# frozen_string_literal: true

class OAuth::AuthorizedApplicationsController < Doorkeeper::AuthorizedApplicationsController
  prepend_before_action :store_current_location
  before_action :require_not_suspended!, only: :destroy

  before_action :set_last_used_at_by_app, only: :index, unless: -> { request.format == :json }

  skip_before_action :require_functional!

  layout 'admin'

  include Localized

  def destroy
    Web::PushSubscription.unsubscribe_for(params[:id], current_resource_owner)
    application = Doorkeeper::Application.find_by(id: params[:id])
    OAuthTokens::Revocation.disconnect_for_application(application.id, resource_owner: current_resource_owner) if application
    super
  end

  private

  def store_current_location
    store_location_for(:user, request.url)
  end

  def require_not_suspended!
    forbidden if current_account.unavailable?
  end

  def set_last_used_at_by_app
    @last_used_at_by_app = Doorkeeper::AccessToken.last_used_by_application(current_resource_owner.id)
  end
end
