# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed conversation listing', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:other) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:statuses') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'lists only owned conversations ordered by the last status', :aggregate_failures do
    a, b = Array.new(2) { Fabricate(:status, account: other.account, visibility: :direct) }
    newer = Fabricate(:account_conversation, account: user.account, status_ids: [b.id], participant_account_ids: [other.account_id])
    older = Fabricate(:account_conversation, account: user.account, status_ids: [a.id], participant_account_ids: [other.account_id])
    Fabricate(:account_conversation, account: other.account, status_ids: [b.id], participant_account_ids: [user.account_id])
    expect(NativeConversationIndexQueries::Page).to receive(:variant).with(:older).once.and_call_original

    list_conversations

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([newer.id.to_s, older.id.to_s])
    expect(response.parsed_body.first[:accounts].pluck(:id)).to eq([other.account_id.to_s])
  end

  it 'uses status cursors and returns the nearer newer page, ignoring since_id when min_id is set', :aggregate_failures do
    rows = Array.new(4) { Fabricate(:account_conversation, account: user.account) }
    query = "?since_id=#{rows.last.last_status_id}&min_id=#{rows.first.last_status_id}&limit=2"
    expect(NativeConversationIndexQueries::Page).to receive(:variant).with(:newer, :min_id).once.and_call_original

    list_conversations(query)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq(rows[1, 2].reverse.map { |row| row.id.to_s })
    expect(response).to include_pagination_headers(
      prev: api_v1_conversations_url(limit: 2, min_id: rows[2].last_status_id),
      next: api_v1_conversations_url(limit: 2, max_id: rows[1].last_status_id)
    )
  end

  it 'uses stock behavior for repeated parameters', :aggregate_failures do
    Fabricate(:account_conversation, account: user.account)
    expect(NativeConversationIndexQueries::Page).not_to receive(:variant)

    list_conversations('?limit=2&limit=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.size).to eq(1)
  end

  it 'checks read scope before loading the page' do
    token.update!(scopes: 'write:conversations')
    expect(NativeConversationIndexQueries::Page).not_to receive(:variant)

    list_conversations

    expect(response).to have_http_status(:forbidden)
  end

  def list_conversations(query = '')
    path = "/api/v1/conversations#{query}"
    headers
    ApplicationRecord.connection_pool.release_connection
    get path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
