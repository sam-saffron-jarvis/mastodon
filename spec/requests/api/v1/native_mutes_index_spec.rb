# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed mute list authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:mutes'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'returns only owned entries, retaining mute-ID pagination and live expiry', :aggregate_failures do
    live = Fabricate(:mute, account: user.account, expires_at: 1.day.from_now)
    expired = Fabricate(:mute, account: user.account, expires_at: 1.day.ago)
    outside = Fabricate(:mute)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    list_mutes("?limit=2&max_id=#{outside.id}")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id, :mute_expires_at)).to eq([
      [expired.target_account_id.to_s, nil],
      [live.target_account_id.to_s, live.expires_at.iso8601(3)],
    ])
    expect(response).to include_pagination_headers(
      next: api_v1_mutes_url(limit: 2, max_id: live.id),
      prev: api_v1_mutes_url(limit: 2, since_id: expired.id)
    )
  end

  it 'keeps additional query fields on the existing path', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    list_mutes('?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def list_mutes(query)
    path = "/api/v1/mutes#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
