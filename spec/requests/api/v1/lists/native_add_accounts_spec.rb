# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list membership add authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  let(:list) { Fabricate(:list, account: user.account) }
  let(:member) { Fabricate(:account) }
  let(:path) { "/api/v1/lists/#{list.id}/accounts" }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'adds the followed account and preserves the merge enqueue', :aggregate_failures do
    user.account.follow!(member)
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    allow(Lists::List).to receive(:find_owned!).and_call_original

    add_accounts(path, [member.id.to_s])

    expect(response).to have_http_status(:ok)
    expect(Lists::List).not_to have_received(:find_owned!)
    expect(list.accounts).to include(member)
    expect(MergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list').once
  end

  it 'does not add to a foreign list even when the viewer follows the member', :aggregate_failures do
    other_list = Fabricate(:list)
    user.account.follow!(member)
    allow(Lists::List).to receive(:find_owned!).and_call_original

    add_accounts("/api/v1/lists/#{other_list.id}/accounts", [member.id.to_s])

    expect(response).to have_http_status(:not_found)
    expect(Lists::List).not_to have_received(:find_owned!)
    expect(other_list.accounts).to be_empty
    expect(MergeWorker.jobs).to be_empty
  end

  it 'keeps requests with query parameters on the existing ownership path', :aggregate_failures do
    user.account.follow!(member)
    expect(Lists::List).to receive(:find_owned!).with(user.account_id, list.id.to_s).and_call_original

    add_accounts("#{path}?unused=1", [member.id.to_s])

    expect(response).to have_http_status(:ok)
    expect(list.accounts).to include(member)
  end

  it 'does not capture a typed snapshot for other JSON shapes', :aggregate_failures do
    user.account.follow!(member)
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    expect(Lists::List).to receive(:find_owned!).with(user.account_id, list.id.to_s).and_call_original

    add_accounts(path, [member.id.to_s], extra: true)

    expect(response).to have_http_status(:ok)
    expect(list.accounts).to include(member)
  end

  def add_accounts(url, ids, **extra)
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    post url, params: { account_ids: ids, **extra }, headers: request_headers, as: :json, env: { 'REQUEST_URI' => url }
  end
end
