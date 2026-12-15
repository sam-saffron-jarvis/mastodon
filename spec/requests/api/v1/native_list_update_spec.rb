# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List update authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  it 'updates the owned list with the exact editor body', :aggregate_failures do
    list = Fabricate(:list, account: user.account)

    update_list(list, list.id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include('id' => list.id.to_s, 'title' => 'Updated 🐘', 'exclusive' => true, 'replies_policy' => 'followed')
  end

  it 'keeps the route target when the body ID differs', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    other = Fabricate(:list, account: user.account)

    update_list(list, other.id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.fetch('id')).to eq(list.id.to_s)
    expect(Lists::List.find_owned!(user.account_id, other.id).title).to eq(other.title)
  end

  def update_list(list, body_id)
    path = "/api/v1/lists/#{list.id}"
    request_headers = headers.merge('Content-Type' => 'application/json')
    payload = { id: body_id.to_s, title: 'Updated 🐘', exclusive: true, replies_policy: 'followed' }
    put path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
