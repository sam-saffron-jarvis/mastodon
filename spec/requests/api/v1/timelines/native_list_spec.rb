# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'List timeline authorization', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:list) { Fabricate(:list, account: user.account) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:lists') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'loads an owned list before reading its feed', :aggregate_failures do
    status = Fabricate(:status)
    redis.zadd("feed:list:#{list.id}", status.id, status.id)
    expect(ListQueries::OwnedById).to receive(:call).with(anything, account_id: user.account_id, id: list.id).once.and_call_original

    request_list(list)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([status.id.to_s])
  end

  it 'renders list rows directly and does not backfill past discarded Redis members' do
    old = Fabricate(:status)
    deleted = Fabricate(:status)
    reply = Fabricate(:status, thread: old)
    deleted.discard!
    redis.zadd("feed:list:#{list.id}", [old, deleted, reply].map { |item| [item.id, item.id] })
    headers
    allow(Status).to receive(:instantiate).and_call_original

    events = capture_notifications('sql.qsql') { request_list(list, query: '?limit=2') }
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.sole).to include(id: reply.id.to_s, in_reply_to_id: old.id.to_s)
    expect(events.map { |event| event.payload[:label] }).not_to include('HomeStatusPageQueries::Related')
    expect(Status).not_to have_received(:instantiate)
  end

  it 'does not read the Redis feed of a foreign list' do
    other = Fabricate(:list)
    expect(ListFeed).not_to receive(:new)

    request_list(other)

    expect(response).to have_http_status(:not_found)
  end

  it 'accepts a bounded timeline page request' do
    id = list.id
    expect(Lists::List).to receive(:find_owned!).with(user.account_id, id.to_s).once.and_call_original

    request_list(list, query: '?limit=1')

    expect(response).to have_http_status(:ok)
  end

  def request_list(record, query: '')
    path = "/api/v1/timelines/list/#{record.id}#{query}"
    headers
    get path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
