# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed notification request dismissal', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:notifications'

  let(:request_record) { Fabricate(:notification_request, account: user.account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'dismisses the owned request and enqueues filtered cleanup', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeNotificationRequestQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: request_record.id).once.and_call_original

    dismiss_request(request_record)

    expect(response).to have_http_status(:ok)
    expect(NotificationPermission.exists?(account_id: user.account_id, from_account_id: request_record.from_account_id)).to be false
    expect(NotificationRequest.exists?(request_record.id)).to be false
    expect(FilteredNotificationCleanupWorker).to have_enqueued_sidekiq_job(user.account_id, request_record.from_account_id).once
  end

  it 'does not dismiss a foreign request', :aggregate_failures do
    foreign = Fabricate(:notification_request)
    expect(NativeNotificationRequestQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: foreign.id).once.and_call_original

    dismiss_request(foreign)

    expect(response).to have_http_status(:not_found)
    expect(NotificationRequest.exists?(foreign.id)).to be true
    expect(FilteredNotificationCleanupWorker.jobs).to be_empty
  end

  def dismiss_request(record)
    url = "/api/v1/notifications/requests/#{record.id}/dismiss"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
