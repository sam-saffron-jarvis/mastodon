# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed account unblock authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:blocks'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'removes the owned remote block and enqueues the existing Undo intent', :aggregate_failures do
    account = Fabricate(:remote_account, protocol: :activitypub)
    block = Fabricate(:block, account: user.account, target_account: account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    unblock_account(account)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, blocking: false)
    expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(a_string_including('"type":"Undo"', block.uri, account.uri), user.account_id, account.inbox_url)
  end

  it 'keeps extra query fields on the normal path', :aggregate_failures do
    account = Fabricate(:account)
    Fabricate(:block, account: user.account, target_account: account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    unblock_account(account, '?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, blocking: false)
  end

  def unblock_account(account, query = '')
    path = "/api/v1/accounts/#{account.id}/unblock#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
