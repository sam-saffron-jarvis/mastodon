# frozen_string_literal: true

class Settings::SessionsController < Settings::BaseController
  skip_before_action :require_functional!

  before_action :require_not_suspended!

  def destroy
    SessionActivation.revoke_for_user!(current_user.id, params[:id])
    redirect_to edit_user_registration_path, notice: t('sessions.revoke_success')
  end
end
