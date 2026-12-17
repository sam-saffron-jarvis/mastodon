# frozen_string_literal: true

module Settings
  module TwoFactorAuthentication
    class WebauthnCredentialsController < BaseController
      include ChallengableConcern

      skip_before_action :check_self_destruct!
      skip_before_action :require_functional!

      before_action :require_challenge!, only: [:new]
      before_action :redirect_invalid_webauthn, only: [:index, :destroy], unless: -> { current_user.webauthn_enabled? }

      def index; end
      def new; end

      def options
        options_for_create = WebAuthn::Credential.options_for_create(
          user: {
            name: current_user.account.username,
            display_name: current_user.account.username,
            id: UserSecurity::SecurityKeys.ensure_handle!(current_user),
          },
          exclude: WebauthnCredential.allowed_ids_for(current_user.id),
          authenticator_selection: { user_verification: 'discouraged' }
        )

        session[:webauthn_challenge] = options_for_create.challenge

        render json: options_for_create, status: 200
      end

      def create
        webauthn_credential = WebAuthn::Credential.from_create(JSON.parse(params.require(:credential)))

        if webauthn_credential.verify(session[:webauthn_challenge])
          enrollment = UserSecurity::SecurityKeys.enroll(
            current_user,
            external_id: webauthn_credential.id,
            public_key: webauthn_credential.public_key,
            nickname: params[:nickname],
            sign_count: webauthn_credential.sign_count
          )

          if enrollment.credential.persisted?
            @recovery_codes = enrollment.recovery_codes
            if enrollment.first_key
              UserMailer.webauthn_enabled(current_user).deliver_later!
            else
              UserMailer.webauthn_credential_added(current_user, nickname: enrollment.credential.nickname).deliver_later!
            end

            if @recovery_codes
              flash.now[:success] = I18n.t('webauthn_credentials.create.success')
              render 'settings/two_factor_authentication/recovery_codes/index'
            else
              redirect_to settings_two_factor_authentication_methods_path, flash: { success: I18n.t('webauthn_credentials.create.success') }
            end
          else
            render_creation_error(:unprocessable_content)
          end
        else
          render_creation_error(:unauthorized)
        end
      rescue JSON::ParserError, WebAuthn::Error
        render_creation_error(:unprocessable_content)
      end

      def destroy
        removal = UserSecurity::SecurityKeys.remove(current_user, params[:id])
        if removal
          flash[:success] = I18n.t('webauthn_credentials.destroy.success')

          case removal.event
          when :credential_deleted
            UserMailer.webauthn_credential_deleted(current_user, nickname: removal.credential.nickname).deliver_later!
          when :webauthn_disabled
            UserMailer.webauthn_disabled(current_user).deliver_later!
          when :two_factor_disabled
            UserMailer.two_factor_disabled(current_user).deliver_later!
          end
        else
          flash[:error] = I18n.t('webauthn_credentials.destroy.error')
        end
        redirect_to settings_two_factor_authentication_methods_path
      end

      private

      def render_creation_error(status)
        flash.now[:error] = I18n.t('webauthn_credentials.create.error')
        render :new, status: status
      end

      def redirect_invalid_webauthn
        redirect_to settings_two_factor_authentication_methods_path, flash: { error: t('webauthn_credentials.not_enabled') }
      end
    end
  end
end
