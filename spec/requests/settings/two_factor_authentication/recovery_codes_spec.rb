# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Settings TwoFactorAuthentication RecoveryCodes' do
  describe 'POST /settings/two_factor_authentication/recovery_codes' do
    context 'when signed in' do
      it 'replaces the stored hashes but does not change the authenticator secret', :aggregate_failures do
        user = Fabricate(:user, encrypted_password: '', otp_required_for_login: true, otp_secret: User.generate_otp_secret)
        secret = user.otp_secret
        old_codes = user.generate_otp_backup_codes!
        user.save!
        sign_in user

        post settings_two_factor_authentication_recovery_codes_path

        expect(response).to have_http_status(:ok)
        expect(user.reload.otp_secret).to eq(secret)
        displayed_codes = response.parsed_body.css('ol.recovery-codes samp').map(&:text)
        expect(displayed_codes).to all(be_present)
        expect(displayed_codes.size).to eq(old_codes.size)
        expect(displayed_codes & old_codes).to be_empty
        displayed_codes.zip(user.otp_backup_codes).each do |code, hash|
          expect(Devise::Encryptor.compare(User, hash, code)).to be true
        end
        expect(user.invalidate_otp_backup_code!(old_codes.first)).to be false
      end
    end

    context 'when signed out' do
      it 'redirects to sign in page' do
        post settings_two_factor_authentication_recovery_codes_path

        expect(response)
          .to redirect_to(new_user_session_path)
      end
    end
  end
end
