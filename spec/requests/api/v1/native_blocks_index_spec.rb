# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed block list authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:blocks'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'retains owner isolation, suspended target exclusion, and block-ID pagination', :aggregate_failures do
    block = Fabricate(:block, account: user.account)
    Fabricate(:block, account: user.account, target_account: Fabricate(:account, suspended: true))
    outside = Fabricate(:block)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    list_blocks("?limit=1&max_id=#{outside.id}")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: block.target_account_id.to_s))
    expect(response).to include_pagination_headers(
      next: api_v1_blocks_url(limit: 1, max_id: block.id),
      prev: api_v1_blocks_url(limit: 1, since_id: block.id)
    )
  end

  it 'keeps extra query fields on the existing path', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    list_blocks('?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def list_blocks(query)
    path = "/api/v1/blocks#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
