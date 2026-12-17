# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Immediate idempotent status creation', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:application) { Fabricate(:application, name: 'Original client') }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application:, scopes:) }
  let(:key) { 'retry-plain' }
  let(:keyed_headers) { headers.merge('Idempotency-Key' => key) }
  let(:redis_key) { "idempotency:status:#{user.account_id}:#{key}" }

  it 'inserts and distributes only once and keeps the original content, scope and application', :aggregate_failures do
    retry_application = Fabricate(:application, name: 'Retry client')
    retry_token = Fabricate(:accessible_access_token, resource_owner_id: user.id, application: retry_application, scopes:)

    create_status(status: 'Original plain post', visibility: 'public')

    expect(response).to have_http_status(:ok)
    original = response.parsed_body
    expect(original).to include(content: '<p>Original plain post</p>', visibility: 'public', application: include(name: 'Original client'))
    expect(response.headers['X-RateLimit-Remaining']).to eq('299')

    create_status(request_headers: keyed_headers.merge('Authorization' => "Bearer #{retry_token.token}"), status: 'Replacement #tag https://example.com', visibility: 'private')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(original)
    expect(response.headers['X-RateLimit-Remaining']).to eq('299')
    id = original.fetch(:id).to_i
    expect(Status.account_feed_statuses(user.account.id, limit: 2).map(&:id)).to eq([id])
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[id]])
    expect(DistributionWorker.jobs.pluck('args')).to eq([[id]])
    expect(redis.get(redis_key)).to eq(id.to_s)
  end

  it 'returns stored content and associations even when the retry body is plain', :aggregate_failures do
    status = Fabricate(:status, account: user.account, text: 'Legacy text', visibility: :public)
    tag = Fabricate(:tag, name: 'storedtag')
    status.add_tag(tag)
    seed_hit(status)

    create_status(status: 'Replacement text')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, tags: [include(name: tag.name)])
    expect(Status.account_feed_statuses(user.account.id, limit: 2).map(&:id)).to eq([status.id])
    expect(DistributionWorker.jobs).to be_empty
  end

  it 'uses one lookup scoped to the account and a kept status under an existing lease', :aggregate_failures do
    status = Fabricate(:status, account: user.account, text: 'Original plain post', visibility: :public)
    seed_hit(status)
    expect(StatusGraphQueries::StatusByAccountAndId).to receive(:call).with(anything, account_id: user.account_id, id: status.id).once.and_call_original

    ApplicationRecord.with_connection { create_status(status: 'Replacement text') }

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s)
    expect(Status.account_feed_statuses(user.account.id, limit: 2).map(&:id)).to eq([status.id])
  end

  it 'does not return or replace a status owned by another account', :aggregate_failures do
    status = Fabricate(:status, account: Fabricate(:user).account, visibility: :public)
    seed_hit(status)

    create_status(status: 'Replacement text')

    expect(response).to have_http_status(:not_found)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'does not return or replace a discarded status on a keyed hit', :aggregate_failures do
    status = Fabricate(:status, account: user.account)
    seed_hit(status)
    status.discard!

    create_status(status: 'Replacement text')

    expect(response).to have_http_status(:not_found)
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(redis.get(redis_key)).to eq(status.id.to_s)
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'does not treat an immediate hit as a scheduled status or publish a replacement', :aggregate_failures do
    status = Fabricate(:status, account: user.account, text: 'Original plain post', visibility: :public)
    seed_hit(status)

    create_status(status: 'Replacement text', scheduled_at: 2.hours.from_now.iso8601)

    expect(response).to have_http_status(:not_found)
    expect(Status.account_feed_statuses(user.account.id, limit: 2).map(&:id)).to eq([status.id])
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'returns a previously keyed reply without incrementing its parent or redistributing it', :aggregate_failures do
    parent = Fabricate(:status)
    create_status(status: 'First reply', in_reply_to_id: parent.id)

    expect(response).to have_http_status(:ok)
    saved = response.parsed_body
    id = saved.fetch(:id).to_i
    expect(saved).to include(in_reply_to_id: parent.id.to_s)

    create_status(status: 'Replaced text', in_reply_to_id: parent.id)

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(saved)
    expect(parent.reload.replies_count).to eq(1)
    expect(Status.find(id).conversation_id).to eq(parent.conversation_id)
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[id]])
  end

  it 'does not work on the post while its same-account idempotency lock is held', :aggregate_failures do
    lock_key = "lock:idempotency:lock:status:#{user.account_id}:#{key}"
    allow(RedisLock).to receive(:acquire).and_wrap_original do |acquire, options, &block|
      acquire.call(options.merge(retry: false), &block)
    end

    RedisLock.acquire(redis:, key: lock_key, autorelease: 60) do |lock|
      expect(lock).to be_acquired
      create_status(status: 'An in-flight retry')
      expect(response).to have_http_status(:service_unavailable)
    end

    expect(Status.kept_count_for_account(user.account.id)).to eq(0)
    expect(redis.get(redis_key)).to be_nil
    expect(ActivityPub::DistributionWorker.jobs).to be_empty
  end

  it 'allows retry after validation failure without storing a key or charging rate', :aggregate_failures do
    create_status(status: '')

    expect(response).to have_http_status(:unprocessable_content)
    expect(redis.get(redis_key)).to be_nil
    expect(RateLimiter.new(user.account, family: :statuses).to_headers['X-RateLimit-Remaining']).to eq('300')
    expect(Status.kept_count_for_account(user.account.id)).to eq(0)

    create_status(status: 'Valid retry')

    expect(response).to have_http_status(:ok)
    expect(Status.account_feed_statuses(user.account.id, limit: 2).sole.text).to eq('Valid retry')
    expect(ActivityPub::DistributionWorker.jobs.size).to eq(1)
  end

  def create_status(request_headers: keyed_headers, **params)
    post '/api/v1/statuses', headers: request_headers, params:
  end

  def seed_hit(status)
    redis.setex(redis_key, 3_600, status.id)
  end
end
