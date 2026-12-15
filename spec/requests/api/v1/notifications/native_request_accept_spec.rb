# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Notification request acceptance' do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  let(:request_record) { Fabricate(:notification_request, account: user.account) }

  it 'accepts the owned request and enqueues unfiltering', :aggregate_failures do
    accept_request(request_record)

    expect(response).to have_http_status(:ok)
    expect(NotificationPermission.exists?(account_id: user.account_id, from_account_id: request_record.from_account_id)).to be true
    expect(NotificationRequest.exists?(request_record.id)).to be false
    expect(UnfilterNotificationsWorker).to have_enqueued_sidekiq_job(user.account_id, request_record.from_account_id).once
    expect(redis.get("notification_unfilter_jobs:#{user.account_id}")).to eq('1')
    expect(redis.ttl("notification_unfilter_jobs:#{user.account_id}")).to be_between(29.minutes.to_i, 30.minutes.to_i)
  end

  it 'does not accept a foreign request', :aggregate_failures do
    foreign = Fabricate(:notification_request)

    accept_request(foreign)

    expect(response).to have_http_status(:not_found)
    expect(NotificationRequest.exists?(foreign.id)).to be true
    expect(UnfilterNotificationsWorker.jobs).to be_empty
  end

  it 'processes each owned request only once in a mixed bulk selection', :aggregate_failures do
    owned = Fabricate.times(2, :notification_request, account: user.account)
    foreign = Fabricate(:notification_request)
    post '/api/v1/notifications/requests/accept', headers: headers, params: { id: [owned.first.id, foreign.id, "0#{owned.first.id}", owned.last.id, 2**63] }

    expect(response).to have_http_status(:ok)
    expect(UnfilterNotificationsWorker.jobs.pluck('args')).to match_array(owned.map { |record| [user.account_id, record.from_account_id] })
    expect(redis.get("notification_unfilter_jobs:#{user.account_id}")).to eq('2')
    expect(NotificationRequest.exists?(foreign.id)).to be(true)
    expect(NotificationRequest.where(id: owned.map(&:id))).to be_empty
  end

  it 'leaves the request in place if enqueue fails, after the permission and merge counter have been set', :aggregate_failures do
    record = request_record
    allow(UnfilterNotificationsWorker).to receive(:perform_async).and_raise('queue unavailable')

    expect { accept_request(record) }.to raise_error('queue unavailable')

    expect(NotificationPermission.exists?(account_id: user.account_id, from_account_id: record.from_account_id)).to be(true)
    expect(redis.get("notification_unfilter_jobs:#{user.account_id}")).to eq('1')
    expect(NotificationRequest.exists?(record.id)).to be(true)
  end

  def accept_request(record)
    url = "/api/v1/notifications/requests/#{record.id}/accept"
    post url, headers: headers
  end
end
