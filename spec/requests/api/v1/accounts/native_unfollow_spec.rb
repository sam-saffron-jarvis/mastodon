# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Native unfollow', :clean_committed_records, inline_jobs: false, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:target) { Fabricate(:account) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:follows') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }
  let(:path) { "/api/v1/accounts/#{target.id}/unfollow" }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
  end

  it 'deletes one local follow without changing the response or enqueues', :aggregate_failures do
    follow = user.account.follow!(target)
    expect(NativeUnfollowQueries::DeleteFollow.variant).to receive(:call).with(anything, id: follow.id).once.and_call_original

    post path, headers: headers, env: { 'REQUEST_URI' => path }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: target.id.to_s, following: false, requested: false)
    expect(Follow.exists?(follow.id)).to be(false)
    expect(UnmergeWorker).to have_enqueued_sidekiq_job(target.id, user.account_id, 'home').once

    post path, headers: headers, env: { 'REQUEST_URI' => path }

    expect(response).to have_http_status(:ok)
    expect(UnmergeWorker).to have_enqueued_sidekiq_job(target.id, user.account_id, 'home').once
  end

  it 'keeps the authorization check ahead of either delete path', :aggregate_failures do
    follow = user.account.follow!(target)
    token.update!(scopes: 'read:accounts')
    expect(NativeUnfollowQueries::DeleteFollow.variant).not_to receive(:call)

    post path, headers: headers, env: { 'REQUEST_URI' => path }

    expect(response).to have_http_status(:forbidden)
    expect(Follow.exists?(follow.id)).to be(true)
  end
end
