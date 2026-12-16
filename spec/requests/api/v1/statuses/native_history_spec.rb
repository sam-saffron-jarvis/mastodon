# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed status history authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:statuses'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'returns saved edits in order to an authorized viewer', :aggregate_failures do
    status = Fabricate(:status, account: user.account, visibility: :private)
    Fabricate(:status_edit, status: status, account: user.account, text: 'First revision')
    Fabricate(:status_edit, status: status, account: user.account, text: 'Second revision')
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    fetch_history(status, headers)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('content')).to eq(['<p>First revision</p>', '<p>Second revision</p>'])
    expect(response.headers['Cache-Control']).not_to include('public')
  end

  it 'still offers publicly cacheable snapshots to anonymous clients', :aggregate_failures do
    status = Fabricate(:status, text: 'Unedited public status')
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    fetch_history(status, {})

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck('content')).to eq(['<p>Unedited public status</p>'])
    expect(response.headers['Cache-Control']).to include('public')
  end

  def fetch_history(status, request_headers)
    path = "/api/v1/statuses/#{status.id}/history"
    ApplicationRecord.connection_pool.release_connection
    get path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
