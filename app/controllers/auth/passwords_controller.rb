# frozen_string_literal: true

class Auth::PasswordsController < Devise::PasswordsController
  skip_before_action :check_self_destruct!
  before_action :redirect_invalid_reset_token, only: :edit, unless: :reset_password_token_is_valid?

  layout 'auth'

  def update
    super do |resource|
      UserSecurity::PasswordChange.after_token_reset(resource) if resource.errors.empty?
    end
  end

  private

  def redirect_invalid_reset_token
    redirect_to new_password_path(resource_name), flash: { error: t('auth.invalid_reset_password_token') }
  end

  def reset_password_token_is_valid?
    UserSecurity::PasswordRecovery.token_present?(resource_class, params[:reset_password_token])
  end
end
