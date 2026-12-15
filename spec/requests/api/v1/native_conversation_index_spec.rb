# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Owned conversation listing', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:other) { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read:statuses') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'lists only owned conversations ordered by the last status', :aggregate_failures do
    a, b = Array.new(2) { Fabricate(:status, account: other.account, visibility: :direct) }
    newer = Fabricate(:account_conversation, account: user.account, status_ids: [b.id], participant_account_ids: [other.account_id])
    older = Fabricate(:account_conversation, account: user.account, status_ids: [a.id], participant_account_ids: [other.account_id])
    Fabricate(:account_conversation, account: other.account, status_ids: [b.id], participant_account_ids: [user.account_id])
    labels = conversation_reads { list_conversations }
    expect(labels.count('AccountConversations::Queries::AccountConversationsByMaxId')).to eq(1)
    expect(labels.count('HomeStatusPageQueries::Related')).to eq(1)
    expect(labels.count('HomeStatusPageQueries::Payloads')).to eq(1)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq([newer.id.to_s, older.id.to_s])
    expect(response.parsed_body.first[:accounts].pluck(:id)).to eq([other.account_id.to_s])
  end

  it 'uses status cursors and returns the nearer newer page, ignoring since_id when min_id is set', :aggregate_failures do
    rows = Array.new(4) { Fabricate(:account_conversation, account: user.account) }
    query = "?since_id=#{rows.last.last_status_id}&min_id=#{rows.first.last_status_id}&limit=2"

    list_conversations(query)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck(:id)).to eq(rows[1, 2].reverse.map { |row| row.id.to_s })
    expect(response).to include_pagination_headers(
      prev: api_v1_conversations_url(limit: 2, min_id: rows[2].last_status_id),
      next: api_v1_conversations_url(limit: 2, max_id: rows[1].last_status_id)
    )
  end

  it 'uses the last repeated limit without bypassing ownership', :aggregate_failures do
    Fabricate(:account_conversation, account: user.account)

    list_conversations('?limit=2&limit=1')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.size).to eq(1)
  end

  it 'checks read scope before loading the page' do
    token.update!(scopes: 'write:conversations')

    labels = conversation_reads { list_conversations }

    expect(response).to have_http_status(:forbidden)
    expect(labels.grep(/AccountConversationsBy/)).to be_empty
  end

  def conversation_reads(&block)
    capture_notifications('sql.qsql', &block).filter_map { |event| event.payload[:label] }
  end

  def list_conversations(query = '')
    path = "/api/v1/conversations#{query}"
    get path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
