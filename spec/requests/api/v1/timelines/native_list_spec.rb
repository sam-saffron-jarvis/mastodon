# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed list timeline authorization', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:list) { Fabricate(:list, account: user.account) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:lists') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'loads an owned list before reading its feed', :aggregate_failures do
    status = Fabricate(:status)
    redis.zadd("feed:list:#{list.id}", status.id, status.id)
    expect(ListQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: list.id).once.and_call_original
    expect(Lists::List).not_to receive(:find_owned!)

    request_list(list)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([status.id.to_s])
  end

  it 'does not read the Redis feed of a foreign list' do
    other = Fabricate(:list)
    expect(ListFeed).not_to receive(:new)

    request_list(other)

    expect(response).to have_http_status(:not_found)
  end

  it 'keeps the stock path for a query string outside this slice' do
    id = list.id
    expect(Lists::List).to receive(:find_owned!).with(user.account_id, id.to_s).once.and_call_original

    request_list(list, query: '?limit=1')

    expect(response).to have_http_status(:ok)
  end

  def request_list(record, query: '')
    path = "/api/v1/timelines/list/#{record.id}#{query}"
    headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
