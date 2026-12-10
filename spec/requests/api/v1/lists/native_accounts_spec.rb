# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list accounts authorization', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication', oauth_scopes: 'read:lists'

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'returns the owned list members after a typed ownership check', :aggregate_failures do
    list = Fabricate(:list, account: user.account)
    member = Fabricate(:account)
    user.account.follow!(member)
    list.accounts << member
    expect(Lists::List).not_to receive(:find_owned!)

    get_members(list)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([member.id.to_s])
  end

  it 'never looks up members for a foreign list' do
    list = Fabricate(:list)
    expect(ListQueries::MemberPage).not_to receive(:variant)

    get_members(list)

    expect(response).to have_http_status(:not_found)
  end

  it 'preserves ownership and pagination on the stock query-string path' do
    list = Fabricate(:list, account: user.account)
    expect(Lists::List).to receive(:find_owned!).with(user.account_id, list.id.to_s).once.and_call_original

    get_members(list, '?limit=0')

    expect(response).to have_http_status(:ok)
  end

  def get_members(list, query = '')
    path = "/api/v1/lists/#{list.id}/accounts#{query}"
    auth_headers = headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: auth_headers, env: { 'REQUEST_URI' => path }
  end
end
