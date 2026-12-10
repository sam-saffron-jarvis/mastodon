# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed poll show authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:statuses'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'uses typed auth without changing remote refresh or the poll representation', :aggregate_failures do
    account = Fabricate(:account, domain: 'poll.example')
    poll = Fabricate(:poll, status: Fabricate(:status, account:), account:, last_fetched_at: nil)
    refresh = instance_double(ActivityPub::FetchRemotePollService, call: nil)
    allow(ActivityPub::FetchRemotePollService).to receive(:new).and_return(refresh)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    show_poll(poll, headers)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: poll.id.to_s, voted: false, own_votes: [])
    expect(refresh).to have_received(:call).with(poll, user.account).once
  end

  it 'keeps the anonymous cache policy and omits voter data', :aggregate_failures do
    poll = Fabricate(:poll)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    show_poll(poll, {})

    expect(response).to have_http_status(:ok)
    expect(response.headers['Cache-Control']).to include('public', 'max-age=15')
    expect(response.parsed_body).not_to have_key(:own_votes)
  end

  def show_poll(poll, request_headers)
    url = "/api/v1/polls/#{poll.id}"
    ApplicationRecord.connection_pool.release_connection
    get url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
