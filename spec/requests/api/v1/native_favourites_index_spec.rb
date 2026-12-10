# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed favourites index authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:favourites'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'preserves the owner collection and favourite-ID pagination', :aggregate_failures do
    favourite = Fabricate(:favourite, account: user.account)
    other = Fabricate(:favourite)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    list_favourites("?limit=1&max_id=#{other.id}")

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(include(id: favourite.status.id.to_s, favourited: true))
    expect(response).to include_pagination_headers(
      next: api_v1_favourites_url(limit: 1, max_id: favourite.id),
      prev: api_v1_favourites_url(limit: 1, min_id: favourite.id)
    )
  end

  it 'keeps extra query fields on the normal path', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    list_favourites('?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to be_empty
  end

  def list_favourites(query)
    path = "/api/v1/favourites#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
