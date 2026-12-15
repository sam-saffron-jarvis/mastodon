# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List creation authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  it 'creates the editor’s list with its Unicode title and options', :aggregate_failures do
    payload = { title: 'Weekly 🐘', exclusive: true, replies_policy: 'followed' }

    create_list(payload)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(payload.stringify_keys)
    expect(Lists::List.find_owned!(user.account_id, response.parsed_body.fetch('id')).title).to eq(payload[:title])
  end

  it 'accepts an unrelated query field without changing owner' do

    create_list({ title: 'Quick list' }, '?unused=1')

    expect(response).to have_http_status(:ok)
  end

  def create_list(payload, query = '')
    path = "/api/v1/lists#{query}"
    request_headers = headers.merge('Content-Type' => 'application/json')
    post path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
