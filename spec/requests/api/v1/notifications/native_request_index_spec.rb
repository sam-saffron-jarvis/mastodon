# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed notification request index authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:notifications'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'keeps the owner, suspended sender and page filters on the normal relation', :aggregate_failures do
    older = Fabricate(:notification_request, account: user.account)
    newer = Fabricate(:notification_request, account: user.account)
    Fabricate(:notification_request, account: user.account, from_account: Fabricate(:account, suspended_at: Time.current))
    Fabricate(:notification_request)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    get_requests("?since_id=#{older.id}&limit=1")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([newer.id.to_s])
    expect(response.headers['Link']).to include("max_id=#{newer.id}", "min_id=#{newer.id}")
  end

  it 'does not capture a snapshot for unknown query keys', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    get_requests('?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def get_requests(query)
    url = "/api/v1/notifications/requests#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
