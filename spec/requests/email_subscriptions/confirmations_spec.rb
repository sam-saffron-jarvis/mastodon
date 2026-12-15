# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Email Subscriptions Confirmation' do
  describe 'GET /email_subscriptions/confirmation' do
    let!(:email_subscription) { Fabricate(:email_subscription, confirmed_at: nil) }

    it 'confirms a subscription and accepts the same link without changing its confirmation time' do
      path = email_subscriptions_confirmation_path(confirmation_token: email_subscription.confirmation_token)
      expect { get path }.to change { email_subscription.reload.confirmed? }.from(false).to(true)
      expect(response).to have_http_status(:ok)
      confirmed_at = email_subscription.confirmed_at

      travel 1.hour do
        get path
        expect(response).to have_http_status(:ok)
        expect(email_subscription.reload.confirmed_at).to eq(confirmed_at)
      end
    end

    it 'does not treat an absent, malformed or unknown token as a confirmation link' do
      Fabricate(:email_subscription, confirmed_at: Time.current)

      [nil, '', ['invalid'], 'unknown'].each do |token|
        get email_subscriptions_confirmation_path, params: { confirmation_token: token }
        expect(response).to have_http_status(:not_found)
      end
      expect(email_subscription.reload).to_not be_confirmed
    end
  end
end
