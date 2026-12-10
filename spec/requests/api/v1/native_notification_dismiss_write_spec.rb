# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification dismiss write', use_transactional_tests: false, clean_committed_records: true do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  before { Setting.registrations_mode = 'open' }

  let(:write_headers) { headers.merge('X-Qsql-Write' => '1') }

  def dismiss(id, native:)
    ClimateControl.modify(QSQL_WRITE_EXPERIMENT: (native ? '1' : nil)) do
      capture_notifications(/\A(?:native\.write_spike|sql\.qsql)\z/) { post "/api/v1/notifications/#{id}/dismiss", headers: write_headers }
    end
  end

  [false, true].each do |native|
    it "dismisses and reconciles the sender with native=#{native}", :aggregate_failures do
      sender = Fabricate(:remote_account)
      status = Fabricate(:status, account: sender)
      notification = Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
      other = Fabricate(:notification, account: user.account)
      pending = NotificationRequest.create!(account: user.account, from_account: sender, last_status: status)

      events = dismiss(notification.id, native:)

      expect(events.filter_map { |event| event.payload[:label] }).to eq(native ? ['NativeNotificationDismissQueries::OwnedNotification'] : [])
      expect(events.select { |event| event.name == 'native.write_spike' }.map(&:payload)).to eq(native ? [{ endpoint: :notification_dismiss, path: :native, reason: :supported }] : [])
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq({})
      expect(Notification.exists?(notification.id)).to be(false)
      expect(Notification.exists?(other.id)).to be(true)
      expect(NotificationRequest.exists?(pending.id)).to be(false)
    end
  end

  it 'reconciles the sender on the default bearer path without diagnostic headers', :aggregate_failures do
    sender = Fabricate(:remote_account)
    status = Fabricate(:status, account: sender)
    notification = Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true)
    pending = NotificationRequest.create!(account: user.account, from_account: sender, last_status: status)
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
    auth_headers = headers
    path = "/api/v1/notifications/#{notification.id}/dismiss"
    ApplicationRecord.connection_pool.release_connection
    expect(NativeNotificationDismissQueries::OwnedNotification).to receive(:call).with(anything, account_id: user.account_id, id: notification.id).once.and_call_original

    post path, headers: auth_headers, env: { 'REQUEST_URI' => path }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(Notification.exists?(notification.id)).to be(false)
    expect(NotificationRequest.exists?(pending.id)).to be(false)
  end

  it 'returns the same 404 for another account’s notification as for a missing one', :aggregate_failures do
    foreign = Fabricate(:notification)
    events = dismiss(foreign.id, native: true)
    expect(events.filter_map { |event| event.payload[:label] }).to eq(['NativeNotificationDismissQueries::OwnedNotification'])
    expect(events.map(&:payload)).not_to include(a_hash_including(endpoint: :notification_dismiss, path: :stock))
    expect(response).to have_http_status(:not_found)
    foreign_body = response.body

    dismiss(9_223_372_036_854_775_807, native: false)
    expect(response).to have_http_status(:not_found)
    expect(response.body).to eq(foreign_body)
    expect(Notification.exists?(foreign.id)).to be(true)
  end

  it 'keeps noncanonical IDs on the stock parser', :aggregate_failures do
    notification = Fabricate(:notification, account: user.account)
    events = dismiss("0#{notification.id}", native: true)

    expect(response).to have_http_status(:ok)
    expect(events.map(&:payload)).to eq([{ endpoint: :notification_dismiss, path: :stock, reason: :unsupported_shape }])
    expect(Notification.exists?(notification.id)).to be(false)
  end
end
