# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed account lookup authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'resolves a known remote account using the existing resolver and account serializer', :aggregate_failures do
    account = Fabricate(:account, username: 'looked_up', domain: 'remote.example')
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    lookup('acct=looked_up%40remote.example')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, acct: account.acct)
    expect(response.headers['Cache-Control']).not_to include('public')
  end

  it 'keeps deleted targets hidden after typed authorization' do
    account = Fabricate(:account, requested_deletion_at: 1.hour.ago)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    lookup("acct=#{account.username}")

    expect(response).to have_http_status(:not_found)
  end

  it 'leaves additional query fields on the existing path', :aggregate_failures do
    account = Fabricate(:account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    lookup("acct=#{account.username}&unused=1")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s)
  end

  def lookup(query)
    path = "/api/v1/accounts/lookup?#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
