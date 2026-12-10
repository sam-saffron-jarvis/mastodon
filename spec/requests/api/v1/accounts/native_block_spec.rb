# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed account block authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:blocks'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'blocks the remote target and enqueues the existing delivery intent', :aggregate_failures do
    account = Fabricate(:remote_account, protocol: :activitypub)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    block_account(account)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, blocking: true)
    expect(BlockWorker).to have_enqueued_sidekiq_job(user.account_id, account.id)
    expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(a_string_including('"type":"Block"', account.uri), user.account_id, account.inbox_url)
  end

  it 'keeps extra query fields on the normal path', :aggregate_failures do
    account = Fabricate(:account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    block_account(account, '?unused=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, blocking: true)
  end

  def block_account(account, query = '')
    path = "/api/v1/accounts/#{account.id}/block#{query}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
