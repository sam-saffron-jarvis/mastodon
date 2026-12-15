# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List membership remove authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  let(:list) { Fabricate(:list, account: user.account) }
  let(:member) { Fabricate(:account) }
  let(:other_member) { Fabricate(:account) }

  it 'removes only the requested account and preserves the unmerge enqueue', :aggregate_failures do
    [member, other_member].each { |account| user.account.follow!(account) }
    list.add_members!([member, other_member])

    remove_member(list)

    expect(response).to have_http_status(:ok)
    expect(Account.by_ids(list.member_account_ids)).to contain_exactly(other_member)
    expect(UnmergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list').once
  end

  it 'leaves a foreign membership unchanged', :aggregate_failures do
    foreign = Fabricate(:list)
    foreign.account.follow!(member)
    foreign.add_members!(member)

    remove_member(foreign)

    expect(response).to have_http_status(:not_found)
    expect(Account.by_ids(foreign.member_account_ids)).to include(member)
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'preserves removal with unrelated query parameters', :aggregate_failures do
    user.account.follow!(member)
    list.add_members!(member)

    remove_member(list, '&unused=1')

    expect(response).to have_http_status(:ok)
    expect(Account.by_ids(list.member_account_ids)).to be_empty
  end

  def remove_member(list, query_suffix = '')
    url = "/api/v1/lists/#{list.id}/accounts?account_ids%5B%5D=#{member.id}#{query_suffix}"
    request_headers = headers
    delete url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
