# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed reblogged-by authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'preserves the reblog cursor and excludes blocked accounts', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    alice, bob, blocked = Fabricate.times(3, :account)
    first = Fabricate(:status, account: alice, reblog_of_id: status.id)
    Fabricate(:status, account: blocked, reblog_of_id: status.id)
    last = Fabricate(:status, account: bob, reblog_of_id: status.id)
    user.account.block!(blocked)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    fetch_rebloggers(status, "?limit=1&max_id=#{last.id}")

    expect(response).to have_http_status(:ok).and include_pagination_headers(
      prev: api_v1_status_reblogged_by_index_url(status_id: status.id, limit: 1, since_id: first.id),
      next: api_v1_status_reblogged_by_index_url(status_id: status.id, limit: 1, max_id: first.id)
    )
    expect(response.parsed_body.pluck('id')).to eq([alice.id.to_s])
  end

  it 'does not reveal the rebloggers of an invisible private status', :aggregate_failures do
    status = Fabricate(:status, visibility: :private)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    fetch_rebloggers(status)

    expect(response).to have_http_status(:not_found)
    expect(response.headers['Link']).to be_nil
  end

  def fetch_rebloggers(status, query = '')
    path = "/api/v1/statuses/#{status.id}/reblogged_by#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
