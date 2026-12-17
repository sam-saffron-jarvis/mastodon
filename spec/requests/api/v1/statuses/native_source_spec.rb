# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed status source authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:statuses'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'returns the existing source properties to the authorized viewer', :aggregate_failures do
    status = Fabricate(:status, account: user.account, visibility: :private, text: 'Unformatted **text**', spoiler_text: 'Content warning')
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    fetch_source(status)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq('id' => status.id.to_s, 'text' => status.text, 'spoiler_text' => status.spoiler_text)
  end

  it 'does not reveal the source of a private status to an unrelated viewer', :aggregate_failures do
    status = Fabricate(:status, visibility: :private)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    fetch_source(status)

    expect(response).to have_http_status(:not_found)
    expect(response.parsed_body).not_to have_key('text')
  end

  def fetch_source(status)
    path = "/api/v1/statuses/#{status.id}/source"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
