# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification request dismissal' do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  let(:request_record) { Fabricate(:notification_request, account: user.account) }

  it 'dismisses the owned request and enqueues filtered cleanup', :aggregate_failures do
    dismiss_request(request_record)

    expect(response).to have_http_status(:ok)
    expect(NotificationPermission.exists?(account_id: user.account_id, from_account_id: request_record.from_account_id)).to be false
    expect(NotificationRequest.exists?(request_record.id)).to be false
    expect(FilteredNotificationCleanupWorker).to have_enqueued_sidekiq_job(user.account_id, request_record.from_account_id).once
  end

  it 'does not dismiss a foreign request', :aggregate_failures do
    foreign = Fabricate(:notification_request)

    dismiss_request(foreign)

    expect(response).to have_http_status(:not_found)
    expect(NotificationRequest.exists?(foreign.id)).to be true
    expect(FilteredNotificationCleanupWorker.jobs).to be_empty
  end

  it 'enqueues cleanup only for the selected owned senders and keeps the foreign request', :aggregate_failures do
    owned = Fabricate.times(2, :notification_request, account: user.account)
    foreign = Fabricate(:notification_request)
    post '/api/v1/notifications/requests/dismiss', headers: headers, params: { id: [foreign.id, owned.first.id, owned.last.id, owned.first.id] }

    expect(response).to have_http_status(:ok)
    expect(FilteredNotificationCleanupWorker.jobs.pluck('args')).to match([[user.account_id, match_array(owned.map(&:from_account_id))]])
    expect(NotificationRequest.exists?(foreign.id)).to be(true)
    expect(NotificationRequest.where(id: owned.map(&:id))).to be_empty
  end

  it 'does not remove the request before cleanup has been queued' do
    record = request_record
    allow(FilteredNotificationCleanupWorker).to receive(:perform_async).and_raise('queue unavailable')

    expect { dismiss_request(record) }.to raise_error('queue unavailable')
    expect(NotificationRequest.exists?(record.id)).to be(true)
  end

  def dismiss_request(record)
    url = "/api/v1/notifications/requests/#{record.id}/dismiss"
    post url, headers: headers
  end
end
