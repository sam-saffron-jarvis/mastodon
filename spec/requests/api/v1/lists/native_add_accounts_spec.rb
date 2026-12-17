# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List membership add authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  let(:list) { Fabricate(:list, account: user.account) }
  let(:member) { Fabricate(:account) }
  let(:path) { "/api/v1/lists/#{list.id}/accounts" }

  it 'adds the followed account and preserves the merge enqueue', :aggregate_failures do
    user.account.follow!(member)

    add_accounts(path, [member.id.to_s])

    expect(response).to have_http_status(:ok)
    expect(Account.by_ids(list.member_account_ids)).to include(member)
    expect(MergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list').once
  end

  it 'does not add to a foreign list even when the viewer follows the member', :aggregate_failures do
    other_list = Fabricate(:list)
    user.account.follow!(member)

    add_accounts("/api/v1/lists/#{other_list.id}/accounts", [member.id.to_s])

    expect(response).to have_http_status(:not_found)
    expect(Account.by_ids(other_list.member_account_ids)).to be_empty
    expect(MergeWorker.jobs).to be_empty
  end

  it 'keeps requests with query parameters on the existing ownership path', :aggregate_failures do
    user.account.follow!(member)

    add_accounts("#{path}?unused=1", [member.id.to_s])

    expect(response).to have_http_status(:ok)
    expect(Account.by_ids(list.member_account_ids)).to include(member)
  end

  it 'ignores a scalar account list', :aggregate_failures do
    user.account.follow!(member)

    add_accounts(path, member.id.to_s)

    expect(response).to have_http_status(:ok)
    expect(Account.by_ids(list.member_account_ids)).to be_empty
    expect(MergeWorker.jobs).to be_empty
  end

  def add_accounts(url, ids)
    request_headers = headers
    post url, params: { account_ids: ids }, headers: request_headers, as: :json, env: { 'REQUEST_URI' => url }
  end
end
