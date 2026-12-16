# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Email Subscriptions Accounts' do
  let(:user) { Fabricate(:admin_user) }
  let(:account) { Fabricate :account }

  before { sign_in user }

  context 'when feature is disabled' do
    around do |example|
      original = Rails.application.config.x.email_subscriptions
      Rails.application.config.x.email_subscriptions = false
      example.run
      Rails.application.config.x.email_subscriptions = original
    end

    it 'returns not found' do
      get admin_email_subscriptions_account_path(account.id)

      expect(response)
        .to have_http_status(404)
    end
  end

  describe 'POST /admin/email_subscriptions/accounts/:id/enable' do
    around do |example|
      original = Rails.application.config.x.email_subscriptions
      Rails.application.config.x.email_subscriptions = true
      example.run
    ensure
      Rails.application.config.x.email_subscriptions = original
    end

    it 'sets the preference without changing other saved settings', :aggregate_failures do
      account.user.update_preferences(settings_attributes: { display_own_posts: false })

      post enable_admin_email_subscriptions_account_path(account.id)

      expect(response).to redirect_to(admin_email_subscriptions_account_path(account.id))
      expect(account.user.reload.settings.as_json).to include(email_subscriptions: true, display_own_posts: false)
    end

    context 'without permission to manage settings' do
      let(:user) { Fabricate(:moderator_user) }

      it 'does not change the preference', :aggregate_failures do
        post enable_admin_email_subscriptions_account_path(account.id)

        expect(response).to have_http_status(:forbidden)
        expect(account.user.reload.settings.email_subscriptions).to be false
      end
    end
  end
end
