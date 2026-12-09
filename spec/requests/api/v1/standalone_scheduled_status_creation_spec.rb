# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone scheduled status creation', :clean_committed_records, use_transactional_tests: false do
  include_context 'with API authentication'

  let(:scopes) { 'write:statuses' }
  let(:application) { Fabricate(:application) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, application:, scopes:) }
  let(:text) { '  Plain text for later  ' }
  let(:scheduled_at) { 2.hours.from_now.change(usec: 123_456).iso8601(6) }
  let(:params) { { status: text, scheduled_at: scheduled_at, visibility: 'public', language: 'en' } }

  around do |example|
    pools = HomeTimelineDatabase.instance_variable_get(:@pools)
    writer_config = HomeTimelineDatabase.instance_variable_get(:@writer_config)
    config = ApplicationRecord.connection_pool.db_config
    pool = HomeTimelineDatabase.send(:build_pool, config, Rails.application.config.qsql)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, config)
    HomeTimelineDatabase.instance_variable_set(:@pools, { writing: pool, reading: pool }.freeze)
    example.run
  ensure
    HomeTimelineDatabase.instance_variable_set(:@pools, pools)
    HomeTimelineDatabase.instance_variable_set(:@writer_config, writer_config)
    pool&.disconnect!
  end

  before do
    headers
    ApplicationRecord.connection_pool.release_connection
  end

  it 'inserts the scheduled row through Rack without Rails SQL or immediate jobs', :aggregate_failures do
    expect(LinkCrawlWorker).to_not receive(:perform_async)
    expect(DistributionWorker).to_not receive(:perform_async)
    expect(ActivityPub::DistributionWorker).to_not receive(:perform_async)
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original

    events = capture_notifications(/\Asql\.(active_record|qsql)\z/) do
      post '/api/v1/statuses', headers: headers, params: params
    end

    expect(response).to have_http_status(:ok)
    rails_sql = events.select { |event| event.name == 'sql.active_record' && event.payload[:name] != 'SCHEMA' }
    expect(rails_sql.map { |event| event.payload[:sql] }).to be_empty
    labels = events.filter_map { |event| event.payload[:label] }
    expect(labels.grep(/\ANativeScheduledStatusQueries::/)).to eq(%w(NativeScheduledStatusQueries::TotalCount NativeScheduledStatusQueries::DailyCount NativeScheduledStatusQueries::Insert))
    expect(labels.grep(/\ANativeStatusCreationQueries::/)).to be_empty
    expect(TriggerWebhookWorker).to_not have_received(:perform_async).with('status.created', 'Status', anything)

    body = response.parsed_body
    row = scheduled_status_row(body.fetch(:id))
    expect(row).to have_attributes(account_id: user.account_id, scheduled_at: Time.iso8601(scheduled_at))
    expect(body).to include(id: row.id.to_s, media_attachments: [], params: include(text: text, application_id: application.id, with_rate_limit: false))
    expect(row.params).to include('text' => text, 'application_id' => application.id, 'scheduled_at' => nil, 'idempotency' => nil, 'with_rate_limit' => false)
    expect(row.params.keys).to_not include('native_plain_schedule', 'native_plain_commit')
    expect(Status.where(account_id: user.account_id)).to_not exist
    expect(Conversation.where(parent_account_id: user.account_id)).to_not exist
  end

  it 'keeps the stock error for a scheduling time inside the minimum offset' do
    expect(NativeScheduledStatusQueries::Insert).to_not receive(:call)

    post '/api/v1/statuses', headers: headers, params: params.merge(scheduled_at: 4.minutes.from_now.iso8601)

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Validation failed: Scheduled at date must be in the future')
    expect(scheduled_status_count(user.account)).to eq(0)
  end

  it 'rejects invalid Status text before entering the scheduled writer' do
    expect(HomeTimelineDatabase).to_not receive(:with_scheduled_status_creation_writer)

    post '/api/v1/statuses', headers: headers, params: params.merge(status: 'a' * (StatusLengthValidator::MAX_CHARS + 1))

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body).to include(error: 'Record invalid')
    expect(scheduled_status_count(user.account)).to eq(0)
  end

  it 'rolls back a failed insert transaction without retrying on Rails' do
    expect(NativeScheduledStatus).to_not receive(:create!)
    expect(NativeScheduledStatusQueries::Insert).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds)
      db.pg.exec('SELECT 1 / 0')
    end

    expect do
      post '/api/v1/statuses', headers: headers, params: params
    end.to raise_error(PG::DivisionByZero)
    expect(scheduled_status_count(user.account)).to eq(0)
  end

  it 'keeps a leased caller on its Rails transaction and rolls back with it' do
    expect(NativeScheduledStatus).to_not receive(:create_standalone!)

    ApplicationRecord.transaction do
      result = PostStatusService.new.call(user.account, text: text, scheduled_at: scheduled_at, visibility: 'public', native_plain_schedule: true)
      expect(result).to be_persisted
      expect(scheduled_status_count(user.account)).to eq(1)
      raise ActiveRecord::Rollback
    end

    expect(scheduled_status_count(user.account)).to eq(0)
  end

  it 'keeps the stock path when Status has a current scope' do
    expect(NativeScheduledStatus).to_not receive(:create_standalone!)

    Status.where(visibility: :public).scoping do
      result = PostStatusService.new.call(user.account, text: text, scheduled_at: scheduled_at, visibility: 'public', native_plain_schedule: true)
      expect(result).to be_persisted
    end

    expect(scheduled_status_count(user.account)).to eq(1)
  end

  it 'keeps attachment binding on the stock path' do
    media = Fabricate(:media_attachment, account: user.account)
    ApplicationRecord.connection_pool.release_connection
    expect(NativeScheduledStatus).to_not receive(:create_standalone!)

    post '/api/v1/statuses', headers: headers, params: params.merge(media_ids: [media.id.to_s])

    expect(response).to have_http_status(:ok)
    expect(media.reload.scheduled_status_id).to eq(response.parsed_body.fetch(:id).to_i)
    expect(media.status_id).to be_nil
  end

  it 'rejects non-insert writes on the scheduled writer and restores its read-only policy' do
    expect do
      HomeTimelineDatabase.with_scheduled_status_creation_writer do |db|
        NativeScheduledStatusQueries::Delete.call(db, id: 42)
      end
    end.to raise_error(ActiveRecord::ReadOnlyError)

    expect do
      HomeTimelineDatabase.with do |db|
        NativeScheduledStatusQueries::Insert.call(db, account_id: user.account_id, params: {}, scheduled_at: Time.iso8601(scheduled_at))
      end
    end.to raise_error(ActiveRecord::ReadOnlyError)
  end
end
