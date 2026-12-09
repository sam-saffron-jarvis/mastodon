# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Immediate idempotent status creation', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:application) { Fabricate(:application, name: 'Original client') }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application:, scopes:) }
  let(:keyed_headers) { headers.merge('Idempotency-Key' => 'retry-plain') }
  let(:redis_key) { "idempotency:status:#{user.account_id}:retry-plain" }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    example.run
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    pool&.disconnect!
  end

  it 'inserts once and renders the persisted post without Rails SQL on either request', :aggregate_failures do
    keyed_headers
    retry_application = Fabricate(:application, name: 'Retry client')
    retry_token = Fabricate(:accessible_access_token, resource_owner_id: user.id, application: retry_application, scopes:)
    ApplicationRecord.connection_pool.release_connection

    miss_events = create_events(keyed_headers, status: 'Original plain post', visibility: 'public')
    expect(response).to have_http_status(:ok)
    original = response.parsed_body
    expect(original).to include(content: '<p>Original plain post</p>', application: include(name: 'Original client'))
    expect(labels(miss_events)).to include('NativeStatusCreationQueries::InsertStandalonePlainStatus')
    expect(rails_sql(miss_events)).to be_empty

    hit_events = create_events(keyed_headers.merge('Authorization' => "Bearer #{retry_token.token}"), status: 'Replacement #tag https://example.com', visibility: 'private')
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to eq(original)
    expect(labels(hit_events)).to include('NativeStatusCreationQueries::OwnedPlainRetry', 'NativeTimelineRelationshipQueries::StatusFlags')
    expect(rails_sql(hit_events)).to be_empty

    id = original.fetch(:id).to_i
    expect(user.account.statuses.pluck(:id)).to eq([id])
    expect(ActivityPub::DistributionWorker.jobs.pluck('args')).to eq([[id]])
    expect(RedisConnection.with { |redis| redis.get(redis_key) }).to eq(id.to_s)
  end

  it 'uses the stock serializer for a stored status with tags even when both texts look plain' do
    status = Fabricate(:status, account: user.account, text: 'Legacy text', visibility: :public)
    tag = Fabricate(:tag, name: 'storedtag')
    status.tags << tag
    seed_hit(status)

    allow(NativeWriteStatusRelationships).to receive(:for).and_call_original
    events = create_events(keyed_headers, status: 'Replacement text', visibility: 'public')

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s, tags: [include(name: tag.name)])
    expect(labels(events)).to include('NativeStatusCreationQueries::OwnedPlainRetry')
    expect(NativeWriteStatusRelationships).to_not have_received(:for)
    expect(user.account.statuses.pluck(:id)).to eq([status.id])
  end

  it 'keeps the owned Rails lookup when the caller already holds a lease' do
    status = Fabricate(:status, account: user.account, text: 'Original plain post', visibility: :public)
    seed_hit(status)

    events = ApplicationRecord.with_connection do
      create_events(keyed_headers, status: 'Replacement text', visibility: 'public')
    end

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body).to include(id: status.id.to_s)
    expect(labels(events)).to_not include('NativeStatusCreationQueries::OwnedPlainRetry')
    expect(rails_sql(events)).to_not be_empty
    expect(user.account.statuses.pluck(:id)).to eq([status.id])
  end

  it 'does not return or replace a status owned by another account' do
    status = Fabricate(:status, account: Fabricate(:user).account, visibility: :public)
    seed_hit(status)

    events = create_events(keyed_headers, status: 'Replacement text', visibility: 'public')

    expect(response).to have_http_status(:not_found)
    expect(labels(events)).to include('NativeStatusCreationQueries::OwnedPlainRetry')
    expect(user.account.statuses).to_not exist
  end

  it 'does not treat an immediate hit as a scheduled status or create a replacement' do
    status = Fabricate(:status, account: user.account, text: 'Original plain post', visibility: :public)
    seed_hit(status)

    events = create_events(keyed_headers, status: 'Replacement text', scheduled_at: 2.hours.from_now.iso8601)

    expect(response).to have_http_status(:not_found)
    expect(labels(events)).to_not include('NativeStatusCreationQueries::OwnedPlainRetry', 'NativeScheduledStatusQueries::Insert')
    expect(user.account.statuses.pluck(:id)).to eq([status.id])
  end

  def create_events(request_headers, **params)
    capture_notifications(/\Asql\.(active_record|qsql)\z/) do
      post '/api/v1/statuses', headers: request_headers, params:
    end
  end

  def rails_sql(events)
    events.filter_map { |event| event.payload[:sql] if event.name == 'sql.active_record' && event.payload[:name] != 'SCHEMA' }
  end

  def labels(events)
    events.filter_map { |event| event.payload[:label] }
  end

  def seed_hit(status)
    keyed_headers
    RedisConnection.with { |redis| redis.setex(redis_key, 3_600, status.id) }
    ApplicationRecord.connection_pool.release_connection
  end
end
