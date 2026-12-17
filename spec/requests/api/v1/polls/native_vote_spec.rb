# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed poll vote authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:statuses'

  let(:poll) { Fabricate(:poll, hide_totals: true, voters_count: 0) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'consumes the typed token and owner and preserves hidden tallies', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    vote

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(voted: true, own_votes: [1], voters_count: 1)
    expect(response.parsed_body.fetch('options').pluck('votes_count')).to eq([nil, nil])
    expect(poll.reload.cached_tallies).to eq([0, 1])
    expect(ActivityPub::DistributePollUpdateWorker).not_to have_enqueued_sidekiq_job
  end

  it 'does not replace the status visibility check', :aggregate_failures do
    post = poll.status
    StatusFixture.write_row(post, visibility: :private)
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    vote

    expect(response).to have_http_status(:not_found)
    expect(poll.own_votes(user.account)).to be_empty
  end

  it 'leaves JSON numeric choices on the existing path', :aggregate_failures do
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    vote([1])

    expect(response).to have_http_status(:ok)
    expect(poll.own_votes(user.account)).to eq([1])
  end

  def vote(choices = ['1'])
    url = "/api/v1/polls/#{poll.id}/votes"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post url, params: { choices: }, headers: request_headers, as: :json, env: { 'REQUEST_URI' => url }
  end
end
