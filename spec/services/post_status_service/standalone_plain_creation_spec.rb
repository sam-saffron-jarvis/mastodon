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

  context 'when replying to a local public root' do
    let(:parent) { Fabricate(:status, visibility: :public) }
    let(:reply_attributes) { attributes.merge(thread: parent) }

    it 'commits the reply before webhook, author and parent stats, URI, activity, and dispatch', :aggregate_failures do
      account
      parent
      ApplicationRecord.connection_pool.release_connection
      expect(described_class.supported?(account, reply_attributes)).to be(true)
      expect(described_class.supported?(account, reply_attributes.merge(text: 'Hello @author'))).to be(false)
      allow(Setting).to receive(:[]).and_call_original
      allow(Setting).to receive(:[]).with('email_subscriptions', source: HomeTimelineDatabase).and_return(false)
      allow(ActivityTracker).to receive(:increment).and_call_original
      expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).ordered.and_call_original
      expect(NativeStatusCreationQueries::IncrementAccountStatusCount).to receive(:call).ordered.and_call_original
      expect(NativeStatusCreationQueries::ParentStatusStat).to receive(:call).ordered.and_wrap_original do |query, db, **binds|
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
        query.call(db, **binds)
      end
      expect(NativeStatusCreationQueries::InsertParentStatusStat).to receive(:call).ordered.and_call_original
      expect(NativeStatusCreationQueries::StoreLocalUri).to receive(:call).ordered.and_call_original
      expect(ActivityTracker).to receive(:increment).with('activity:statuses:local').ordered.and_call_original
      expect(LinkCrawlWorker).to receive(:perform_async).ordered.and_call_original
      service = PostStatusService.new
      status = nil

      events = capture_notifications(/\Asql\.(active_record|qsql)\z/) do
        status = service.call(account, text: 'Plain reply', visibility: 'public', thread: parent, with_rate_limit: true, native_plain_commit: true)
      end

      expect(service).to be_standalone_status
      expect(events.select { |event| event.name == 'sql.active_record' && event.payload[:name] != 'SCHEMA' }).to be_empty
      labels = events.map { |event| event.payload[:label] }
      expect(labels).to include('NativeStatusCreationQueries::InsertStandalonePlainReply')
      expect(labels).not_to include('NativeStatusCreationQueries::InsertRootConversation', 'NativeStatusCreationQueries::LinkRootConversation[timestamp]')
      expect(status.reload).to have_attributes(reply: true, thread: parent, conversation_id: parent.conversation_id,
                                               in_reply_to_account_id: parent.account_id, uri: be_present)
      stat = parent.reload.status_stat
      expect(stat).to have_attributes(replies_count: 1, favourites_count: 0, reblogs_count: 0, quotes_count: 0)
      expect(stat.created_at).to eq(stat.updated_at)
      expect(ActivityPub::DistributionWorker).to have_enqueued_sidekiq_job(status.id)
    end

    it 'updates the sampled row, preserving its creation time and stock clamps', :aggregate_failures do
      stat = parent.create_status_stat!(favourites_count: 7, reblogs_count: 4, quotes_count: 3, created_at: 1.day.ago, updated_at: 1.day.ago)
      stat.update_columns(replies_count: -5, untrusted_favourites_count: -3, untrusted_reblogs_count: StatusStat::MAX_UNTRUSTED_COUNT + 1)
      parent.reload
      original_time = stat.reload.created_at
      allow(NativeStatusCreationQueries::ParentStatusStat).to receive(:call).and_wrap_original do |query, db, **binds|
        query.call(db, **binds).tap { stat.update_columns(replies_count: 10, favourites_count: 8) }
      end

      described_class.new(account, reply_attributes).call

      expect(stat.reload).to have_attributes(created_at: original_time, updated_at: be > original_time, replies_count: 1,
                                             favourites_count: 8, reblogs_count: 4, quotes_count: 3,
                                             untrusted_favourites_count: 0, untrusted_reblogs_count: StatusStat::MAX_UNTRUSTED_COUNT)
    end

    it 'does not replay a committed reply after a competing first stat insert', :aggregate_failures do
      parent
      allow(NativeStatusCreationQueries::ParentStatusStat).to receive(:call).and_wrap_original do |query, db, **binds|
        query.call(db, **binds).tap { StatusStat.create!(status: parent, replies_count: 9) }
      end

      count_before = account.reload.statuses_count
      expect { described_class.new(account, reply_attributes).call }.to raise_error(ActiveRecord::RecordNotUnique)

      status = Status.where(account_id: account.id, in_reply_to_id: parent.id).sole
      expect(status).to have_attributes(in_reply_to_id: parent.id, uri: nil)
      expect(account.reload.statuses_count).to eq(count_before + 1)
      expect(parent.reload.replies_count).to eq(9)
      expect(NativeStatusCreationQueries::ParentStatusStat).to have_received(:call).once
    end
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
