# frozen_string_literal: true

module Settings
  module TwoFactorAuthentication
    class ConfirmationsController < BaseController
      include ChallengableConcern
      include Devise::Controllers::StoreLocation

      skip_before_action :require_functional!

      before_action :require_challenge!
      before_action :ensure_otp_secret

      helper_method :return_to_app_url

      def new
        prepare_two_factor_form
      end

      def create
        enrollment = UserSecurity::OtpEnrollment.confirm(current_user, confirmation_params[:otp_attempt], secret: session[:new_otp_secret])
        if enrollment
          flash.now[:notice] = I18n.t('two_factor_authentication.enabled_success')
          @recovery_codes = enrollment.recovery_codes
          session.delete(:new_otp_secret)

          if @recovery_codes
            render 'settings/two_factor_authentication/recovery_codes/index'
          else
            redirect_to settings_two_factor_authentication_methods_path
          end
        else
          flash.now[:alert] = I18n.t('otp_authentication.wrong_code')
          prepare_two_factor_form
          render :new
        end
      end

      private

      def return_to_app_url
        stored_location_for(:user)
      end

      def confirmation_params
        params.expect(form_two_factor_confirmation: [:otp_attempt])
      end

      def prepare_two_factor_form
        @confirmation = Form::TwoFactorConfirmation.new
        @new_otp_secret = session[:new_otp_secret]
        @provision_url = UserSecurity::OtpEnrollment.provisioning_uri(@new_otp_secret, account_name: current_user.email, issuer: Rails.configuration.x.local_domain)
        @qrcode = RQRCode::QRCode.new(@provision_url)
      end

      def ensure_otp_secret
        redirect_to settings_otp_authentication_path if session[:new_otp_secret].blank?
      end
    end
  end
end
