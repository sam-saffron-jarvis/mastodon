# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list detail authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'returns the owned list through the existing owner-scoped query', :aggregate_failures do
    list = Fabricate(:list, account: user.account, exclusive: true)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original
    expect(ListQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: list.id).once.and_call_original

    fetch_list(list)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('id' => list.id.to_s, 'title' => list.title, 'exclusive' => true)
  end

  it 'does not reveal a different viewer’s list', :aggregate_failures do
    list = Fabricate(:list)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    fetch_list(list)

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).not_to have_key('title')
  end

  def fetch_list(list)
    path = "/api/v1/lists/#{list.id}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
