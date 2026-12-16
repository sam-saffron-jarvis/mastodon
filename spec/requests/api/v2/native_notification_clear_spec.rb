# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Clearing v2 notifications' do
  include NotificationFixtureHelpers

  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  it 'clears only the bearer owner’s rows without reconciling requests, even with a different signed-in session', :aggregate_failures do
    sender = Fabricate(:remote_account)
    status = Fabricate(:status, account: sender)
    session_user = Fabricate(:user)
    sign_in(session_user)
    Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
    foreign = Fabricate(:notification, account: session_user.account)
    pending = Fabricate(:notification_request, account: user.account, from_account: sender, last_status: status)

    post "/api/v2/notifications/clear?account_id=#{foreign.account_id}", headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(stored_notification_count(user.account)).to be_zero
    expect(Notifications.exists?(foreign.id)).to be(true)
    expect(NotificationRequests.find(pending.id).notifications_count).to eq(1)
  end

  context 'with a read-only token' do
    let(:scopes) { 'read:notifications' }

    it 'does not clear the owner’s notifications', :aggregate_failures do
      notice = Fabricate(:notification, account: user.account)

      post '/api/v2/notifications/clear', headers: headers

      expect(response).to have_http_status(:forbidden)
      expect(Notifications.exists?(notice.id)).to be(true)
    end
  end
end
