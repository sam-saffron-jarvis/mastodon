# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list creation authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'creates the editor’s list with its Unicode title and options', :aggregate_failures do
    payload = { title: 'Weekly 🐘', exclusive: true, replies_policy: 'followed' }
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    create_list(payload)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(payload.stringify_keys)
    expect(Lists::List.find_owned!(user.account_id, response.parsed_body.fetch('id')).title).to eq(payload[:title])
  end

  it 'keeps noncanonical query requests on the original authorization path' do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    create_list({ title: 'Quick list' }, '?unused=1')

    expect(response).to have_http_status(:ok)
  end

  def create_list(payload, query = '')
    path = "/api/v1/lists#{query}"
    request_headers = headers.merge('Content-Type' => 'application/json')
    ApplicationRecord.connection_pool.release_connection
    post path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
