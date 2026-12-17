# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Filter status creation' do
  include_context 'with API authentication', oauth_scopes: 'write:filters'

  let(:filter) { Fabricate(:custom_filter, account: user.account) }
  let(:status) { Fabricate(:status) }

  it 'persists the owned status rule', :aggregate_failures do
    post_status_rule(filter)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(status_id: status.id.to_s)
    expect(FilterRepository.new(user.account).find(filter.id).statuses.map(&:status_id)).to eq([status.id])
  end

  it 'does not allow a rule in another account’s filter', :aggregate_failures do
    foreign = Fabricate(:custom_filter)

    post_status_rule(foreign)

    expect(response).to have_http_status(:not_found)
    expect(FilterRepository.new(Account.find(foreign.account_id)).find(foreign.id).statuses).to be_empty
  end

  it 'retains route precedence when the JSON filter ID differs', :aggregate_failures do
    foreign = Fabricate(:custom_filter)
    post_status_rule(filter, body_filter_id: foreign.id.to_s)

    expect(response).to have_http_status(:ok)
    expect(FilterRepository.new(user.account).find(filter.id).statuses.map(&:status_id)).to eq([status.id])
  end

  def post_status_rule(category, body_filter_id: category.id.to_s)
    url = "/api/v2/filters/#{category.id}/statuses"
    request_headers = headers
    params = { filter_id: body_filter_id, status_id: status.id.to_s }
    post url, params:, headers: request_headers, as: :json, env: { 'REQUEST_URI' => url }
  end
end
