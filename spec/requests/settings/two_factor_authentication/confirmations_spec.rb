# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings 2FA Confirmations' do
  describe 'POST /settings/two_factor_authentication/confirmations' do
    let(:user) { Fabricate(:user, encrypted_password: '') } # Empty password skips the password challenge.
    let(:secret) { ROTP::Base32.random }

    before do
      allow(User).to receive(:generate_otp_secret).and_return(secret)
      sign_in user
      post settings_otp_authentication_path # Sets `session[:new_otp_secret]` which is needed for next step
    end

    it 'does not enroll with the wrong proof, and enrolls with the correct one', :aggregate_failures do
      freeze_time do
        code = ROTP::TOTP.new(secret).now
        invalid_code = code.tr('0-9', 'a-j')
        post settings_two_factor_authentication_confirmation_path(form_two_factor_confirmation: { otp_attempt: invalid_code })

        expect(response.parsed_body).to have_css('.flash-message', text: I18n.t('otp_authentication.wrong_code'))
        expect(user.reload).not_to be_otp_required_for_login
        expect(user.otp_secret).to be_nil

        post settings_two_factor_authentication_confirmation_path(form_two_factor_confirmation: { otp_attempt: code })

        expect(response.parsed_body).to have_css('ol.recovery-codes samp')
        expect(user.reload).to be_otp_required_for_login
        expect(user.otp_secret).to eq(secret)
      end
    end

    it 'gracefully handles invalid nested params' do
      post settings_two_factor_authentication_confirmation_path(form_two_factor_confirmation: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end

  context 'when not signed in' do
    it 'redirects on POST to create' do
      post settings_two_factor_authentication_confirmation_path(form_two_factor_confirmation: { otp_attempt: '123456' })

      expect(response)
        .to redirect_to(new_user_session_path)
    end

    it 'redirects on GET to new' do
      get new_settings_two_factor_authentication_confirmation_path

      expect(response)
        .to redirect_to(new_user_session_path)
    end
  end
end
