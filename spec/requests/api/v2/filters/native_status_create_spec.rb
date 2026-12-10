# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed filter status creation authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:filters'

  let(:filter) { Fabricate(:custom_filter, account: user.account) }
  let(:status) { Fabricate(:status) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'consumes the typed bearer and persists the status rule', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    post_status_rule(filter)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(status_id: status.id.to_s)
    expect(FilterRepository.new(user.account).find(filter.id).statuses.map(&:status_id)).to eq([status.id])
  end

  it 'does not allow a rule in another account’s filter', :aggregate_failures do
    foreign = Fabricate(:custom_filter)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    post_status_rule(foreign)

    expect(response).to have_http_status(:not_found)
    expect(FilterRepository.new(Account.find(foreign.account_id)).find(foreign.id).statuses).to be_empty
  end

  it 'retains route precedence when the JSON filter ID differs', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    foreign = Fabricate(:custom_filter)
    post_status_rule(filter, body_filter_id: foreign.id.to_s)

    expect(response).to have_http_status(:ok)
    expect(FilterRepository.new(user.account).find(filter.id).statuses.map(&:status_id)).to eq([status.id])
  end

  def post_status_rule(category, body_filter_id: category.id.to_s)
    url = "/api/v2/filters/#{category.id}/statuses"
    request_headers = headers
    params = { filter_id: body_filter_id, status_id: status.id.to_s }
    ApplicationRecord.connection_pool.release_connection
    post url, params:, headers: request_headers, as: :json, env: { 'REQUEST_URI' => url }
  end
end
