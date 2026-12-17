# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed account mute authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:mutes'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'keeps a timed mute and its job intents on the existing service path', :aggregate_failures do
    account = Fabricate(:account)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    expect(NativeApiAuthQueries::StatusCreateOwner).to receive(:call).with(anything, owner_id: user.id).once.and_call_original

    mute(account, notifications: false, duration: 21_600)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, muting: true, muting_notifications: false, muting_expires_at: be_present)
    expect(MuteWorker).to have_enqueued_sidekiq_job(user.account_id, account.id)
    expect(DeleteMuteWorker.jobs.size).to eq(1)
  end

  it 'keeps an omitted notifications field on the normal path', :aggregate_failures do
    account = Fabricate(:account)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)

    mute(account, duration: 0)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: account.id.to_s, muting: true, muting_notifications: true)
  end

  def mute(account, **payload)
    path = "/api/v1/accounts/#{account.id}/mute"
    request_headers = headers.merge('Content-Type' => 'application/json')
    ApplicationRecord.connection_pool.release_connection
    post path, params: payload.to_json, headers: request_headers, env: { 'REQUEST_URI' => path }
  end
end
