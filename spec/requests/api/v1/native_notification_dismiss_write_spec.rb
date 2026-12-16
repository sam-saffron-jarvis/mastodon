# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification dismissal' do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  let(:sender) { Fabricate(:remote_account) }
  let(:status) { Fabricate(:status, account: sender) }
  let!(:notification) { Fabricate(:notification, account: user.account, activity: status, type: :mention, filtered: true) }
  let!(:pending) { Fabricate(:notification_request, account: user.account, from_account: sender, last_status: status) }

  def dismiss(id = notification.id, params: nil, request_headers: headers)
    post "/api/v1/notifications/#{id}/dismiss", params: params, headers: request_headers
  end

  it 'updates the sender’s request count, deleting it after the last filtered mention', :aggregate_failures do
    remaining = Fabricate(:notification, account: user.account, activity: Fabricate(:status, account: sender), type: :mention, filtered: true)
    other = Fabricate(:notification, account: user.account)
    NotificationRequests.reconsider_existence!(pending)
    expect(NotificationRequests.find(pending.id).notifications_count).to eq(2)

    expect(Notification).not_to receive(:new)

    dismiss

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq({})
    expect(Notifications.exists?(notification.id)).to be(false)
    expect(NotificationRequests.find(pending.id).notifications_count).to eq(1)

    dismiss(remaining.id)

    expect(response).to have_http_status(:ok)
    expect(NotificationRequests.exists?(pending.id)).to be(false)
    expect(Notifications.exists?(other.id)).to be(true)
  end

  it 'recounts an existing request even when the last status link was cleared', :aggregate_failures do
    Fabricate(:notification, account: user.account, activity: Fabricate(:status, account: sender), type: :mention, filtered: true)
    NotificationRequests.update_preview!(pending, last_status_id: nil)
    expect(NotificationRequests.find(pending.id)).to have_attributes(last_status_id: nil, notifications_count: 2)

    dismiss

    expect(response).to have_http_status(:ok)
    expect(NotificationRequests.find(pending.id)).to have_attributes(last_status_id: nil, notifications_count: 1)
  end

  it 'returns the same 404 for another account’s notification as for a missing one', :aggregate_failures do
    foreign = Fabricate(:notification)
    dismiss(foreign.id)
    expect(response).to have_http_status(:not_found)
    foreign_body = response.body

    dismiss(9_223_372_036_854_775_807)
    expect(response).to have_http_status(:not_found)
    expect(response.body).to eq(foreign_body)
    expect(Notifications.exists?(foreign.id)).to be(true)
  end

  it 'retains integer ID casting and takes the notification ID from the route', :aggregate_failures do
    other = Fabricate(:notification, account: user.account)

    dismiss("0#{notification.id}", params: { id: other.id }, request_headers: headers.merge('X-Qsql-Write' => '1'))

    expect(response).to have_http_status(:ok)
    expect(Notifications.exists?(notification.id)).to be(false)
    expect(Notifications.exists?(other.id)).to be(true)
  end

  it 'returns 404 for IDs outside the database range' do
    dismiss(9_223_372_036_854_775_808)

    expect(response).to have_http_status(:not_found)
  end

  it 'rolls back the notification and request together if reconciliation fails', :aggregate_failures do
    allow(NotificationRequestQueries::Delete).to receive(:call).and_wrap_original do |original, db, **binds|
      original.call(db, **binds)
      raise 'notification request reconciliation failed'
    end

    expect { dismiss }.to raise_error('notification request reconciliation failed')
    expect(Notifications.exists?(notification.id)).to be(true)
    expect(NotificationRequests.find(pending.id).notifications_count).to eq(1)
  end

  context 'with a read-only bearer and a signed-in session' do
    let(:scopes) { 'read:notifications' }

    it 'does not bypass the bearer’s missing scope', :aggregate_failures do
      sign_in(user)
      dismiss

      expect(response).to have_http_status(:forbidden)
      expect(Notifications.exists?(notification.id)).to be(true)
      expect(NotificationRequests.find(pending.id).notifications_count).to eq(1)
    end
  end
end
