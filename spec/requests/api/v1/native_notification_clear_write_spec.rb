# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Clearing v1 notifications' do
  include NotificationFixtureHelpers

  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  let(:path) { '/api/v1/notifications/clear' }

  it 'repeatedly clears only owned notifications without reconciling requests', :aggregate_failures do
    sender = Fabricate(:remote_account, suspended: true)
    status = Fabricate(:status, account: sender)
    Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
    Fabricate(:notification, account: user.account)
    foreign = Fabricate(:notification)
    pending = Fabricate(:notification_request, account: user.account, from_account: sender, last_status: status)

    2.times do
      post path, headers: headers, params: { account_id: foreign.account_id }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
    end

    expect(stored_notification_count(user.account)).to be_zero
    expect(Notifications.exists?(foreign.id)).to be(true)
    expect(NotificationRequests.find(pending.id).notifications_count).to eq(1)
  end

  context 'with forgery protection enabled' do
    around do |example|
      original = ActionController::Base.allow_forgery_protection
      ActionController::Base.allow_forgery_protection = true
      example.run
    ensure
      ActionController::Base.allow_forgery_protection = original
    end

    it 'rejects an unauthenticated cross-origin POST with a browser session', :aggregate_failures do
      notice = Fabricate(:notification, account: user.account)
      sign_in(user)

      post path, headers: { 'Origin' => 'https://different.example', 'X-Qsql-Write' => '1' }

      expect(response).to have_http_status(:unauthorized)
      expect(Notifications.exists?(notice.id)).to be(true)
    end
  end
end
