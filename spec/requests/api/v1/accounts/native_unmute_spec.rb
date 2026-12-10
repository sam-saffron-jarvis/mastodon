# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed account unmute authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:mutes'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'unmutes the followed account and keeps the existing home merge', :aggregate_failures do
    account = Fabricate(:account)
    Fabricate(:follow, account: user.account, target_account: account)
    Fabricate(:mute, account: user.account, target_account: account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    unmute(account)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, following: true, muting: false, muting_notifications: false)
    expect(MergeWorker).to have_enqueued_sidekiq_job(account.id, user.account_id, 'home')
  end

  it 'keeps extra query fields on the existing path', :aggregate_failures do
    account = Fabricate(:account)
    Fabricate(:mute, account: user.account, target_account: account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    unmute(account, '?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, muting: false)
    expect(MergeWorker).not_to have_enqueued_sidekiq_job(any_args)
  end

  def unmute(account, query = '')
    path = "/api/v1/accounts/#{account.id}/unmute#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
