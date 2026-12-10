# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Typed conversation read action', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:conversation) { Fabricate(:account_conversation, account: user.account, unread: true) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:conversations') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    UserRole.everyone
  end

  it 'uses the authorized typed read and retains the stock update and job', :aggregate_failures do
    version = conversation.lock_version
    redis.set("subscribed:timeline:direct:#{user.account_id}", 1)
    expect(NativeConversationReadQueries::Owned).to receive(:call).with(anything, account_id: user.account_id, id: conversation.id).once.and_call_original

    mark_read(conversation)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: conversation.id.to_s, unread: false)
    expect(conversation.reload).to have_attributes(unread: false, lock_version: version + 1)
    expect(PushConversationWorker).to have_enqueued_sidekiq_job(conversation.id).once
  end

  it 'does not update a conversation owned by a different account', :aggregate_failures do
    other = Fabricate(:account_conversation, unread: true)
    expect(NativeConversationReadQueries::Owned).to receive(:call).with(anything, account_id: user.account_id, id: other.id).once.and_call_original

    mark_read(other)

    expect(response).to have_http_status(:not_found)
    expect(other.reload).to be_unread
    expect(PushConversationWorker.jobs).to be_empty
  end

  it 'checks scope before the typed lookup', :aggregate_failures do
    token.update!(scopes: 'read:statuses')
    expect(NativeConversationReadQueries::Owned).not_to receive(:call)

    mark_read(conversation)

    expect(response).to have_http_status(:forbidden)
    expect(conversation.reload).to be_unread
  end

  it 'leaves a noncanonical query on the original action', :aggregate_failures do
    expect(NativeConversationReadQueries::Owned).not_to receive(:call)

    mark_read(conversation, query: '?unused=1')

    expect(response).to have_http_status(:ok)
    expect(conversation.reload).not_to be_unread
  end

  def mark_read(record, query: '')
    path = "/api/v1/conversations/#{record.id}/read#{query}"
    headers
    ApplicationRecord.connection_pool.release_connection
    post path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
