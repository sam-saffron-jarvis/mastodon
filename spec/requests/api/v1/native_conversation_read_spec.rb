# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Conversation read ownership', :clean_committed_records, use_transactional_tests: false do
  let(:user) { Fabricate(:user) }
  let(:conversation) { Fabricate(:account_conversation, account: user.account, unread: true) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'write:conversations') }
  let(:headers) { { 'Authorization' => "Bearer #{token.token}" } }

  it 'marks an owned conversation read and publishes its update', :aggregate_failures do
    version = conversation.lock_version
    redis.set("subscribed:timeline:direct:#{user.account_id}", 1)
    expect(AccountConversations::Queries::FindAccountConversationForAccount).to receive(:call).with(anything, account_id: user.account_id, id: conversation.id).once.and_call_original

    mark_read(conversation)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: conversation.id.to_s, unread: false)
    expect(conversation.reload).to have_attributes(unread: false, lock_version: version + 1)
    expect(PushConversationWorker).to have_enqueued_sidekiq_job(conversation.id).once
  end

  it 'does not update a conversation owned by a different account', :aggregate_failures do
    other = Fabricate(:account_conversation, unread: true)
    expect(AccountConversations::Queries::FindAccountConversationForAccount).to receive(:call).with(anything, account_id: user.account_id, id: other.id).once.and_call_original

    mark_read(other)

    expect(response).to have_http_status(:not_found)
    expect(other.reload).to be_unread
    expect(PushConversationWorker.jobs).to be_empty
  end

  it 'checks scope before the ownership lookup', :aggregate_failures do
    token.update!(scopes: 'read:statuses')
    expect(AccountConversations::Queries::FindAccountConversationForAccount).not_to receive(:call)

    mark_read(conversation)

    expect(response).to have_http_status(:forbidden)
    expect(conversation.reload).to be_unread
  end

  it 'still checks ownership with an unrelated query field', :aggregate_failures do
    mark_read(conversation, query: '?unused=1')

    expect(response).to have_http_status(:ok)
    expect(conversation.reload).not_to be_unread
  end

  it 'marks the owned row unread and preserves the version on a no-op repeat', :aggregate_failures do
    conversation.update!(unread: false)
    initial_version = conversation.lock_version
    path = "/api/v1/conversations/#{conversation.id}/unread"

    2.times do
      post path, headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(id: conversation.id.to_s, unread: true)
      expect(conversation.reload).to have_attributes(unread: true, lock_version: initial_version + 1)
    end
  end

  it 'deletes only an owned conversation and does not publish a delete update', :aggregate_failures do
    foreign = Fabricate(:account_conversation)
    own = conversation
    redis.set("subscribed:timeline:direct:#{user.account_id}", 1)

    delete "/api/v1/conversations/#{foreign.id}", headers: headers
    expect(response).to have_http_status(:not_found)
    expect(foreign.reload).to be_persisted

    delete "/api/v1/conversations/#{own.id}", headers: headers
    expect(response).to have_http_status(:ok)
    expect { own.reload }.to raise_error(Mastodon::Persistence::RecordNotFound)
    expect(PushConversationWorker.jobs).to be_empty
  end

  def mark_read(record, query: '')
    path = "/api/v1/conversations/#{record.id}/read#{query}"
    post path, headers: headers, env: { 'REQUEST_URI' => path }
  end
end
