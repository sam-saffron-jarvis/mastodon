# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list update authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'updates the owned list with the exact editor body', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    update_list(list, list.id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('id' => list.id.to_s, 'title' => 'Updated 🐘', 'exclusive' => true, 'replies_policy' => 'followed')
  end

  it 'falls back without changing the route target when the body ID differs', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    other = Fabricate(:list, account: user.account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    update_list(list, other.id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch('id')).to eq(list.id.to_s)
    expect(Lists::List.find_owned!(user.account_id, other.id).title).to eq(other.title)
  end

  def update_list(list, body_id)
    path = "/api/v1/lists/#{list.id}"
    request_headers = headers.merge('Content-Type' => 'application/json')
    payload = { id: body_id.to_s, title: 'Updated 🐘', exclusive: true, replies_policy: 'followed' }
    ApplicationRecord.connection_pool.release_connection
    put path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
