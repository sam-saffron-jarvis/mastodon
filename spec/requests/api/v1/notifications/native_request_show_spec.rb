# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed notification request show', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'renders the owned request with the established serializer', :aggregate_failures do
    record = Fabricate(:notification_request, account: user.account)
    expect(NativeNotificationRequestQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: record.id).once.and_call_original

    show_request(record)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: record.id.to_s, account: a_hash_including(id: record.from_account_id.to_s), last_status: a_hash_including(id: record.last_status_id.to_s))
  end

  it 'keeps a foreign request hidden', :aggregate_failures do
    record = Fabricate(:notification_request)
    expect(NativeNotificationRequestQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: record.id).once.and_call_original

    show_request(record)

    expect(response).to have_http_status(:not_found)
  end

  def show_request(record)
    url = "/api/v1/notifications/requests/#{record.id}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
