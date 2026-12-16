# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Auth Passwords' do
  describe 'GET /auth/password/edit' do
    it 'accepts a known token without materializing its user', :aggregate_failures do
      user = Fabricate(:user)
      raw_token = user.send_reset_password_instructions

      statements = capture_notifications('sql.qsql') do
        get edit_user_password_path, params: { reset_password_token: raw_token }
      end.map { |event| event.payload[:label] }

      expect(response).to have_http_status(:ok)
      expect(statements.count('UserSecurity::Queries::ResetTokenExists')).to eq(1)
      expect(statements).not_to include('UserQueries::FindByResetPasswordToken')
    end

    context 'with invalid reset_password_token' do
      it 'redirects to #new' do
        get edit_user_password_path, params: { reset_password_token: 'some_invalid_value' }

        expect(response)
          .to redirect_to new_user_password_path
      end
    end
  end

  describe 'PUT /auth/password' do
    let(:user) { Fabricate(:user) }
    let(:password) { 'reset0password' }

    it 'revokes only the reset owner’s OAuth token after a valid reset', :aggregate_failures do
      token = Fabricate(:access_token, resource_owner_id: user.id)
      other_token = Fabricate(:access_token, resource_owner_id: Fabricate(:user).id)
      raw_token = user.send_reset_password_instructions

      put user_password_path, params: { user: { password: password, password_confirmation: password, reset_password_token: raw_token } }

      expect(user.reload).to be_valid_password(password)
      expect(token.reload).to be_revoked
      expect(other_token.reload).not_to be_revoked
    end

    context 'with invalid reset_password_token' do
      it 'renders reset password and retains password' do
        put user_password_path, params: { user: { password: password, password_confirmation: password, reset_password_token: 'some_invalid_value' } }

        expect(response.body)
          .to include(I18n.t('auth.set_new_password'))

        expect(User.find(user.id))
          .to be_present
          .and be_valid_password(user.password)
      end
    end
  end
end
