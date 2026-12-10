# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed v2 notification dismissal', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:notifications') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'dismisses an owned ungrouped notification and reconciles the sender', :aggregate_failures do
    sender = Fabricate(:account)
    status = Fabricate(:status, account: sender)
    notice = Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
    pending = NotificationRequest.create!(account: user.account, from_account: sender, last_status: status)
    expect(NativeNotificationDismissQueries::OwnedNotification).to receive(:call).with(anything, account_id: user.account_id, id: notice.id).once.and_call_original

    dismiss("ungrouped-#{notice.id}")

    expect(response).to have_http_status(:ok)
    expect(Notification.exists?(notice.id)).to be(false)
    expect(NotificationRequest.exists?(pending.id)).to be(false)
  end

  it 'treats a foreign ungrouped ID as a successful no-op', :aggregate_failures do
    notice = Fabricate(:notification)
    expect(NativeNotificationDismissQueries::OwnedNotification).to receive(:call).with(anything, account_id: user.account_id, id: notice.id).once.and_call_original

    dismiss("ungrouped-#{notice.id}")

    expect(response).to have_http_status(:ok)
    expect(Notification.exists?(notice.id)).to be(true)
  end

  it 'takes the token snapshot but retains Rails enumeration for a group', :aggregate_failures do
    key = 'follow-492001'
    owned = Fabricate.times(2, :notification, account: user.account, group_key: key)
    foreign = Fabricate(:notification, group_key: key)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeNotificationDismissQueries::OwnedNotification).not_to receive(:call)

    dismiss(key)

    expect(response).to have_http_status(:ok)
    expect(Notification.where(id: owned.map(&:id))).to be_empty
    expect(Notification.exists?(foreign.id)).to be(true)
  end

  def dismiss(key)
    path = "/api/v2/notifications/#{key}/dismiss"
    auth_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: auth_headers, env: { 'REQUEST_URI' => path }
  end
end
