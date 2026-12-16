# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'API V1 Accounts FollowerAccounts' do
  include_context 'with API authentication', oauth_scopes: 'read:accounts'

  let(:account) { Fabricate(:account) }
  let(:alice)   { Fabricate(:account) }
  let(:bob)     { Fabricate(:account) }

  before do
    alice.follow!(account)
    bob.follow!(account)
  end

  describe 'GET /api/v1/accounts/:acount_id/followers' do
    it 'returns accounts following the given account', :aggregate_failures do
      get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body)
        .to contain_exactly(
          hash_including(id: alice.id.to_s),
          hash_including(id: bob.id.to_s)
        )
    end

    it 'uses the edge for this profile even if a follower followed someone else later', :aggregate_failures do
      edge = Follow.find_pair_by_ids(bob.id, account.id)
      bob.follow!(Fabricate(:account))

      get "/api/v1/accounts/#{account.id}/followers", params: { limit: 1 }, headers: headers

      expect(response.parsed_body.pluck('id')).to eq([bob.id.to_s])
      expect(response.headers['Link']).to include("max_id=#{edge.id}", "since_id=#{edge.id}")
    end

    it 'fills a page after excluding hidden followers' do
      user.account.block!(bob)
      get "/api/v1/accounts/#{account.id}/followers", params: { limit: 1 }, headers: headers
      expect(response.parsed_body.pluck('id')).to eq([alice.id.to_s])
    end

    it 'does not return blocked users', :aggregate_failures do
      user.account.block!(bob)
      get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body)
        .to contain_exactly(
          hash_including(id: alice.id.to_s)
        )
    end

    context 'when requesting user is blocked' do
      before do
        account.block!(user.account)
      end

      it 'hides results' do
        get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers
        expect(response.parsed_body.size).to eq 0
      end
    end

    context 'when requesting user is the account owner' do
      let(:user) { account.user }

      it 'returns all accounts, including muted accounts' do
        account.mute!(bob)
        get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers

        expect(response.parsed_body)
          .to contain_exactly(
            hash_including(id: alice.id.to_s),
            hash_including(id: bob.id.to_s)
          )
      end
    end

    context 'when request account is permanently deleted' do
      before do
        AccountLifecycle::Availability.request_deletion!(account)
        account.deletion_request.destroy
      end

      it 'returns http not found' do
        get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers

        expect(response).to have_http_status(404)
      end
    end

    context 'when request account is pending deletion' do
      before do
        AccountLifecycle::Availability.request_deletion!(account)
      end

      it 'returns http not found' do
        get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers

        expect(response).to have_http_status(404)
      end
    end
  end

  it 'renders stored counters for accounts on the visible follower page' do
    alice.account_stat.update!(followers_count: 42)
    bob.account_stat.update!(followers_count: 17)

    get "/api/v1/accounts/#{account.id}/followers", params: { limit: 2 }, headers: headers

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to contain_exactly(
      include(id: alice.id.to_s, followers_count: 42),
      include(id: bob.id.to_s, followers_count: 17)
    )
  end
end
