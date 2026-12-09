# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostStatusService::StandalonePlainCreation, :clean_committed_records, use_transactional_tests: false do
  subject(:creation) { described_class.new(account, attributes) }

  let(:account) { Fabricate(:account) }
  let(:attributes) do
    { text: '  Plain standalone post  ', visibility: 'public', sensitive: false, spoiler_text: '', language: 'en',
      ordered_media_attachment_ids: [], media_attachments: [], quote_approval_policy: 0, rate_limit: true }
  end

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

  it 'selects the standalone writer only when there is no Rails lease' do
    account
    ApplicationRecord.connection_pool.release_connection

    expect(described_class.supported?(account, attributes)).to be(true)
    expect(described_class.supported?(account, attributes.merge(text: 'Includes @author'))).to be(false)
    expect(described_class.supported?(account, attributes.merge(in_reply_to_id: 42))).to be(false)
    ApplicationRecord.with_connection do
      expect(described_class.supported?(account, attributes)).to be(false)
    end
  end

  it 'dispatches an ordinary plain call through the standalone writer without a Rails SQL event' do
    account
    ApplicationRecord.connection_pool.release_connection
    allow(described_class).to receive(:new).and_call_original
    allow(Setting).to receive(:[]).and_call_original
    allow(Setting).to receive(:[]).with('email_subscriptions', source: HomeTimelineDatabase).and_return(false)
    allow(NativeStatusCreationQueries::DispatchChildren).to receive(:call).and_call_original

    status = nil
    events = capture_notifications('sql.active_record') do
      status = PostStatusService.new.call(account, text: 'Standalone public post', visibility: 'public', with_rate_limit: true, native_plain_commit: true)
    end

    expect(described_class).to have_received(:new).once
    expect(NativeStatusCreationQueries::DispatchChildren).to have_received(:call).once
    expect(events.reject { |event| event.payload[:name] == 'SCHEMA' }).to be_empty
    renderer_events = capture_notifications('sql.active_record') do
      NativeWriteStatusRelationships.for(status, account)
      expect(status.status_stat).to be_new_record
      expect(status.status_stat.status).to equal(status)
    end
    expect(renderer_events.reject { |event| event.payload[:name] == 'SCHEMA' }).to be_empty
    expect(ApplicationRecord.connection_pool.active_connection?).to be_falsey
    expect(status.reload).to have_attributes(account_id: account.id, text: 'Standalone public post')
  end

  it 'rejects other writes and restores the default read-only policy' do
    operation = ->(db) { NativeScheduledStatusQueries::Delete.call(db, id: 42) }
    expect { HomeTimelineDatabase.with_status_creation_writer(&operation) }.to raise_error(ActiveRecord::ReadOnlyError)

    expect do
      HomeTimelineDatabase.with do |db|
        NativeStatusCreationQueries::StoreLocalUri.call(db, id: 42, uri: 'fixture')
      end
    end.to raise_error(ActiveRecord::ReadOnlyError)
  end

  it 'commits both root rows before invoking the webhook and completes the post-commit writes', :aggregate_failures do
    account
    allow(TriggerWebhookWorker).to receive(:perform_async).and_wrap_original do |enqueue, event, model, id|
      status = Status.find(id)
      expect(status.conversation.parent_status_id).to eq(id)
      expect(status.uri).to be_nil
      enqueue.call(event, model, id)
    end

    status = creation.call

    expect(status).to be_persisted
    expect(status).to have_attributes(text: 'Plain standalone post', account: account, replies_count: 0)
    expect(status.reload.uri).to be_present
    expect(account.reload.statuses_count).to eq(1)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.created', 'Status', status.id)
  end

  it 'rolls back both rows and restores the Redis rate count if the parent link fails' do
    linker = NativeStatusCreationQueries::LinkRootConversation.variant(:timestamp)
    allow(linker).to receive(:call).and_wrap_original do |query, db, **binds|
      db.pg.exec('SELECT 1 / 0')
      query.call(db, **binds)
    end
    account
    limiter = RateLimiter.new(account, family: :statuses)

    expect do
      expect { creation.call }.to raise_error(PG::DivisionByZero)
    end.to not_change(Status, :count).and not_change(Conversation, :count)
      .and not_change { limiter.to_headers['X-RateLimit-Remaining'] }
    expect(TriggerWebhookWorker).not_to have_enqueued_sidekiq_job('status.created', 'Status', anything)
  end
end
