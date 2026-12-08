# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Polls Votes' do
  let(:user)   { Fabricate(:user) }
  let(:scopes) { 'write:statuses' }
  let(:token)  { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: scopes) }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  describe 'POST /api/v1/polls/:poll_id/votes' do
    let(:poll) { Fabricate(:poll) }
    let(:params) { { choices: %w(1) } }

    before do
      post "/api/v1/polls/#{poll.id}/votes", params: params, headers: headers
    end

    it 'creates a vote', :aggregate_failures do
      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')

      expect(vote).to_not be_nil
      expect(vote.choice).to eq 1

      expect(poll.reload.cached_tallies).to eq [0, 1]
    end

    context 'when a second choice is invalid' do
      let(:params) { { choices: %w(1 9) } }

      it 'rolls back the earlier choice without updating tallies or distributing an update' do
        expect(response).to have_http_status(422)
        expect(vote).to be_nil
        expect(poll.reload.cached_tallies).to eq([0, 0])
        expect(ActivityPub::DistributePollUpdateWorker).to_not have_enqueued_sidekiq_job
      end
    end

    context 'when multiple votes are accepted' do
      let(:poll) { Fabricate(:poll, multiple: true, voters_count: 0) }
      let(:params) { { choices: %w(1 0) } }

      it 'tallies both votes but increments the voters count only once' do
        expect(response).to have_http_status(200)
        expect(response.parsed_body).to include(voted: true, own_votes: contain_exactly(0, 1), votes_count: 2, voters_count: 1)
        expect(poll.reload.cached_tallies).to eq([1, 1])
        expect(ActivityPub::DistributePollUpdateWorker).to have_enqueued_sidekiq_job(poll.status.id)
      end
    end

    context 'when the required choices param is not provided' do
      let(:params) { {} }

      it 'returns http bad request' do
        expect(response).to have_http_status(400)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    private

    def vote
      poll.votes.where(account: user.account).first
    end
  end

  describe 'native vote candidate', use_transactional_tests: false do
    after { DatabaseCleaner.clean_with(:deletion, except: %w(settings user_roles username_blocks)) }

    it 'keeps hidden totals, voter counts and distribution decisions on the service', :aggregate_failures do
      poll = Fabricate(:poll, hide_totals: true, voters_count: 0)

      ClimateControl.modify(QSQL_WRITE_EXPERIMENT: '1') do
        events = capture_notifications('native.write_spike') do
          post "/api/v1/polls/#{poll.id}/votes", params: { choices: %w(1) }, headers: headers.merge('X-Qsql-Write' => '1')
        end
        expect(events.map(&:payload)).to eq([{ endpoint: :poll_vote, path: :stock, reason: :unsupported_shape }])
      end

      expect(response).to have_http_status(200)
      expect(response.parsed_body).to include(voted: true, own_votes: [1], voters_count: 1)
      expect(response.parsed_body.fetch('options').pluck('votes_count')).to eq([nil, nil])
      expect(poll.reload.cached_tallies).to eq([0, 1])
      expect(ActivityPub::DistributePollUpdateWorker).to_not have_enqueued_sidekiq_job
    end
  end
end
