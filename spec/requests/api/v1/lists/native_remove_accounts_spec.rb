# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list membership remove authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'write:lists'

  let(:list) { Fabricate(:list, account: user.account) }
  let(:member) { Fabricate(:account) }
  let(:other_member) { Fabricate(:account) }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'removes only the requested account and preserves the unmerge enqueue', :aggregate_failures do
    [member, other_member].each { |account| user.account.follow!(account) }
    list.accounts << [member, other_member]
    expect(NativeApiAuthQueries::RequestToken).to receive(:call).with(anything, token: token.token).once.and_call_original
    allow(Lists::List).to receive(:find_owned!).and_call_original

    remove_member(list)

    expect(response).to have_http_status(:ok)
    expect(Lists::List).not_to have_received(:find_owned!)
    expect(list.accounts).to contain_exactly(other_member)
    expect(UnmergeWorker).to have_enqueued_sidekiq_job(member.id, list.id, 'list').once
  end

  it 'leaves a foreign membership unchanged', :aggregate_failures do
    foreign = Fabricate(:list)
    foreign.account.follow!(member)
    foreign.accounts << member
    allow(Lists::List).to receive(:find_owned!).and_call_original

    remove_member(foreign)

    expect(response).to have_http_status(:not_found)
    expect(Lists::List).not_to have_received(:find_owned!)
    expect(foreign.accounts).to include(member)
    expect(UnmergeWorker.jobs).to be_empty
  end

  it 'keeps additional query parameters on the established path', :aggregate_failures do
    user.account.follow!(member)
    list.accounts << member
    expect(NativeApiAuthQueries::RequestToken).not_to receive(:call)
    expect(Lists::List).to receive(:find_owned!).with(user.account_id, list.id.to_s).and_call_original

    remove_member(list, '&unused=1')

    expect(response).to have_http_status(:ok)
    expect(list.accounts).to be_empty
  end

  def remove_member(list, query_suffix = '')
    url = "/api/v1/lists/#{list.id}/accounts?account_ids%5B%5D=#{member.id}#{query_suffix}"
    request_headers = headers
    ApplicationRecord.connection_pool.release_connection
    delete url, headers: request_headers, env: { 'REQUEST_URI' => url }
  end
end
