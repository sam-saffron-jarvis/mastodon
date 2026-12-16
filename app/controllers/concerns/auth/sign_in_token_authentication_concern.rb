# frozen_string_literal: true

module Auth::SignInTokenAuthenticationConcern
  extend ActiveSupport::Concern

  included do
    prepend_before_action :authenticate_with_sign_in_token, if: :sign_in_token_required?, only: [:create]
  end

  def sign_in_token_required?
    # Password verification is skipped at this stage, it will happen later if necessary
    user = find_user(allow_unverified: true)
    user && UserSecurity::SignInChallenge.required?(user)
  end

  def authenticate_with_sign_in_token
    user = ensure_first_authentication_step(allow_external: false) { |user| prompt_for_sign_in_token(user) }
    return if user.nil?

    if params.key?(:sign_in_token_resend)
      prompt_for_sign_in_token(user, resend: true)
    elsif user_params[:sign_in_token_attempt].present?
      authenticate_with_sign_in_token_attempt(user)
    end
  end

  def authenticate_with_sign_in_token_attempt(user)
    if check_second_factor_rate_limits(user)
      flash.now[:alert] = I18n.t('users.rate_limited')
      return prompt_for_sign_in_token(user)
    end

    if UserSecurity::SignInChallenge.verify_and_clear!(user, user_params[:sign_in_token_attempt])
      on_authentication_success(user, :sign_in_token)
    else
      on_authentication_failure(user, :sign_in_token, :invalid_sign_in_token)
      flash.now[:alert] = I18n.t('users.invalid_sign_in_token')
      prompt_for_sign_in_token(user)
    end
  end

  def prompt_for_sign_in_token(user, resend: false)
    UserSecurity::SignInChallenge.deliver_if_needed(user, resend:, ip: request.remote_ip, user_agent: request.user_agent)

    register_attempt_in_session(user)
    render :sign_in_token
  end
end
