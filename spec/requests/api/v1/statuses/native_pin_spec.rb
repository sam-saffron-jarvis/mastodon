# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed status pin authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:accounts'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'uses typed bearer auth but keeps the stock pin and Add enqueue', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original

    pin(status)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, pinned: true)
    expect(StatusPins.exists?(account: user.account, status:)).to be(true)
    expect(ActivityPub::RawDistributionWorker).to have_enqueued_sidekiq_job(match_json_values(type: 'Add'), user.account.id).once
  end

  it 'rejects a visible foreign status without pinning or enqueueing', :aggregate_failures do
    status = Fabricate(:status)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original

    pin(status)

    expect(response).to have_http_status(:unprocessable_content)
    expect(StatusPins.exists?(account: user.account, status:)).to be(false)
    expect(ActivityPub::RawDistributionWorker.jobs).to be_empty
  end

  it 'rewinds the cleanup cursor before enqueueing Remove on the typed unpin path', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    Fabricate(:status_pin, account: user.account, status:)
    policy = Fabricate(:account_statuses_cleanup_policy, account: user.account)
    policy.record_last_inspected(status.id + 1)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    allow(ActivityPub::RawDistributionWorker).to receive(:perform_async) do |*|
      expect(policy.last_inspected).to eq(status.id)
      expect(StatusPins.exists?(account: user.account, status:)).to be(false)
    end

    pin(status, action: 'unpin')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, pinned: false)
    expect(ActivityPub::RawDistributionWorker).to have_received(:perform_async).with(match_json_values(type: 'Remove'), user.account.id).once
  end

  def pin(status, action: 'pin')
    path = "/api/v1/statuses/#{status.id}/#{action}"
    auth_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: auth_headers, env: { 'REQUEST_URI' => path }
  end
end
