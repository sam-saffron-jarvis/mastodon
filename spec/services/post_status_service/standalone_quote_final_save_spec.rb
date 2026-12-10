# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostStatusService::StandaloneQuoteFinalSave, :clean_committed_records, use_transactional_tests: false do
  let(:pool) { Status.connection_pool }
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status, visibility: :public, quote_approval_policy: InteractionPolicy::POLICY_FLAGS[:public] << 16) }
  let(:attributes) do
    { text: 'Fixture permitted quote', visibility: :public, sensitive: false, spoiler_text: '', language: 'en',
      media_attachments: [], ordered_media_attachment_ids: [], rate_limit: true }
  end
  let(:poll_sql) { 'SELECT "polls".* FROM "polls" WHERE "polls"."status_id" = $1 LIMIT $2' }
  let(:rails_sql) { [] }
  let(:pg_sql) { [] }
  let(:final_webhooks) { [] }

  around do |example|
    ClimateControl.modify(QSQL_QUOTE_STANDALONE_FINAL_SAVE_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    pool.with_connection do
      account
      target.account
      described_class.prepare!
    end
    pool.release_connection
    @rails_checkouts = 0
    observe_final_connections
  end

  it 'admits the stock final save after all earlier quote phases', :aggregate_failures do
    events = []
    create_quote do |draft|
      phase = described_class.new(draft, described_class.instance_variable_get(:@poll_codecs))
      watch = TracePoint.new(:return) do |call|
        if call.self.equal?(phase) && call.path.end_with?('standalone_quote_final_save.rb')
          events << [call.method_id, call.lineno, !call.return_value.nil? && call.return_value != false]
        end
      end
      cached = Status.reflect_on_all_associations.select { |reflection| draft.association_cached?(reflection.name) }.map(&:name)
      expect(watch.enable { phase.send(:supported?) }).to be(true), [cached, events].inspect
    end
  end

  it 'uses the exact stock autosave poll projection and typed cache binds when disabled', :aggregate_failures do
    status = nil
    ClimateControl.modify(QSQL_QUOTE_STANDALONE_FINAL_SAVE_EXPERIMENT: nil) { status = create_quote }

    expect(rails_sql.pluck(:sql)).to eq(['BEGIN', poll_sql, 'COMMIT'])
    expect(rails_sql.second).to include(name: 'Poll Load')
    expect(rails_sql.second.fetch(:binds).map(&:value_for_database)).to eq([status.id, 1])
    expect(pg_sql).to be_empty
    expect(status.association(:poll)).to be_loaded
    expect_final_webhook(status)
  end

  it 'runs the final save without a Rails checkout or update and exposes its cache miss to stock Rails', :aggregate_failures do
    status = nil
    Poll.cache do
      status = create_quote do |draft|
        expect(draft.association(:poll)).not_to be_loaded
        expect(draft).not_to have_changes_to_save
        expect(draft.quote).to be_accepted
      end
      insert_poll_from_other_connection(status)
      events = capture_notifications('sql.active_record') { expect(Status.find(status.id).poll).to be_nil }
      expect(events).to include(have_attributes(payload: a_hash_including(name: 'Poll Load', sql: poll_sql, cached: true)))
    end

    expect(pg_sql).to eq([['BEGIN'], [poll_sql, [status.id, 1]], ['COMMIT']])
    expect_no_rails_access
    expect(status.saved_changes).to be_empty
    expect(status.association(:poll)).to be_loaded
    expect(status.poll).to be_nil
    expect_final_webhook(status, PG::PQTRANS_IDLE)
  end

  it 'loads a poll committed independently after the pending quote and keeps the actual inverse and types', :aggregate_failures do
    id = nil
    status = create_quote do |draft|
      id = insert_poll_from_other_connection(draft)
      expect(draft.association(:poll)).not_to be_loaded
    end

    expect(pg_sql).to eq([['BEGIN'], [poll_sql, [status.id, 1]], ['COMMIT']])
    expect_no_rails_access
    expect(status.poll).to have_attributes(id:, options: ['One, two', 'Three'], cached_tallies: [1, 2], status_id: status.id)
    expect(status.poll.status).to equal(status)
    expect(status.poll).not_to have_changes_to_save
    expect(status.poll_id).to be_nil
    expect_final_webhook(status, PG::PQTRANS_IDLE)
  end

  it 'uses a real Rails cached miss instead of resampling a poll inserted after it', :aggregate_failures do
    id = nil
    status = Poll.cache do
      create_quote do |draft|
        expect(draft.poll).to be_nil
        draft.association(:poll).reset
        id = insert_poll_from_other_connection(draft)
      end
    end

    expect_no_rails_access
    expect(pg_sql).to be_empty
    expect(status.association(:poll)).to be_loaded
    expect(status.poll).to be_nil
    expect(Poll.uncached { Poll.find_by!(status_id: status.id).id }).to eq(id)
    expect_final_webhook(status, PG::PQTRANS_IDLE)
  end

  it 'uses a real Rails positive cache entry after the stored poll changes', :aggregate_failures do
    id = nil
    status = Poll.cache do
      create_quote do |draft|
        id = insert_poll_from_other_connection(draft)
        expect(draft.poll.options).to eq(['One, two', 'Three'])
        draft.association(:poll).reset
        Thread.new { Poll.with_connection { Poll.where(id:).update_all(options: %w(Four Five)) } }.value
      end
    end

    expect_no_rails_access
    expect(pg_sql).to be_empty
    expect(status.poll.options).to eq(['One, two', 'Three'])
    expect(status.poll.status).to equal(status)
    expect(Poll.uncached { Poll.find(id).options }).to eq(%w(Four Five))
    expect_final_webhook(status, PG::PQTRANS_IDLE)
  end

  it 'preserves validation errors and rolls back only the final save', :aggregate_failures do
    status_id = nil
    expect do
      create_quote do |draft|
        status_id = draft.id
        # Change the persisted snapshot before the checkpoint. It stays clean,
        # but the real save must run the length validator again.
        draft.update_columns(text: 'a' * (StatusLengthValidator::MAX_CHARS + 1))
      end
    end.to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record.errors[:text]).to be_present }

    expect_no_rails_access
    expect(pg_sql).to eq([['BEGIN'], [poll_sql, [status_id, 1]], ['ROLLBACK']])
    expect(final_webhooks).to be_empty
    stored = Status.find(status_id)
    expect(stored.quote).to be_accepted
    expect(stored.mentions.sole).to have_attributes(account_id: target.account_id, silent: true)
  end

  it 'retries only the final save on Rails when the poll projection changes', :aggregate_failures do
    @mismatched_poll_projection = true
    expect(NativeStatusCreationQueries::InsertPendingQuote).to receive(:call).once.and_call_original

    status = create_quote

    expect(pg_sql).to eq([['BEGIN'], [poll_sql, [status.id, 1]], ['ROLLBACK']])
    expect(rails_sql.pluck(:sql)).to eq(['BEGIN', poll_sql, 'COMMIT'])
    expect(Quote.where(status_id: status.id).count).to eq(1)
    expect(status.quote).to be_accepted
    expect_final_webhook(status, PG::PQTRANS_IDLE)
  end

  it 'does not retry the save or enqueue an update when the final COMMIT acknowledgement is lost', :aggregate_failures do
    @lose_commit = true
    status_id = nil
    expect do
      create_quote { |draft| status_id = draft.id }
    end.to raise_error(IOError, 'lost final quote COMMIT result')

    expect_no_rails_access
    expect(pg_sql).to eq([['BEGIN'], [poll_sql, [status_id, 1]], ['COMMIT']])
    expect(final_webhooks).to be_empty
    expect(Quote.find_by!(status_id:).state).to eq('accepted')
  end

  it 'does not admit a denied quote and keeps its committed pending row after a final validation error', :aggregate_failures do
    target.update!(quote_approval_policy: 0)
    pool.release_connection
    status_id = nil
    expect do
      create_quote do |draft|
        status_id = draft.id
        expect(draft.quote).to be_pending
        draft.text = 'a' * (StatusLengthValidator::MAX_CHARS + 1)
      end
    end.to raise_error(ActiveRecord::RecordInvalid)

    expect(pg_sql).to be_empty
    stored = Status.find(status_id)
    expect(stored.text).to eq(attributes[:text])
    expect(stored.quote).to be_pending
    expect(stored.mentions.sole).to have_attributes(account_id: target.account_id, silent: true)
    expect(final_webhooks).to be_empty
  end

  it 'keeps the final save in a caller transaction even with the experiment on', :aggregate_failures do
    id = nil
    ApplicationRecord.transaction do
      status = create_quote
      id = status.id
      expect(Quote.exists?(status_id: id)).to be(true)
      raise ActiveRecord::Rollback
    end

    expect(pg_sql).to be_empty
    expect(rails_sql.pluck(:sql)).to include(poll_sql)
    expect(rails_sql.pluck(:sql) & %w(BEGIN SAVEPOINT COMMIT ROLLBACK)).to be_empty
    expect(Status.exists?(id)).to be(false)
    expect(Quote.exists?(status_id: id)).to be(false)
    expect(final_webhooks).to be_empty
  end

  def create_quote
    allow(Antispam).to receive(:new).and_wrap_original do |build, status|
      build.call(status).tap do |preflight|
        allow(preflight).to receive(:local_preflight_check!).and_wrap_original do |check|
          check.call
          yield status if block_given?
          @final_save = true
        end
      end
    end
    subscriber = ->(event) { rails_sql << event.payload if @final_save && event.payload[:name] != 'SCHEMA' }
    ActiveSupport::Notifications.subscribed(subscriber, 'sql.active_record') do
      PostStatusService::ImmediateCreation.call(account, attributes, allowed_mentions: nil, quoted_status: target, visibility: :public, native_quote_status_insert: true)
    end
  ensure
    @final_save = false
  end

  def observe_final_connections
    allow(pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      @rails_checkouts += 1 if @final_save
      checkout.call(*args)
    end
    allow(Qsql.direct_source).to receive(:with).and_wrap_original do |with, **options, &work|
      with.call(**options) do |db|
        observe_final_postgres(db.pg) if @final_save && options[:connection_owner] == Status
        work.call(db)
      end
    end
    allow(TriggerWebhookWorker).to receive(:perform_async).and_wrap_original do |enqueue, event, model, id|
      final_webhooks << [event, model, id, @final_pg&.transaction_status] if @final_save
      enqueue.call(event, model, id)
    end
  end

  def observe_final_postgres(pg)
    @final_pg = pg
    allow(pg).to receive(:exec).and_wrap_original do |exec, sql, *args, &block|
      pg_sql << [sql] if @final_save
      exec.call(sql, *args, &block).tap do
        raise IOError, 'lost final quote COMMIT result' if @final_save && @lose_commit && sql == 'COMMIT'
      end
    end
    allow(pg).to receive(:exec_params).and_wrap_original do |exec, sql, binds, *args|
      pg_sql << [sql, binds] if @final_save
      exec.call(sql, binds, *args).tap do |result|
        allow(result).to receive(:fields).and_return(['different_projection']) if @final_save && @mismatched_poll_projection && sql == poll_sql
      end
    end
  end

  def insert_poll_from_other_connection(status)
    account_id, status_id = status.account_id, status.id
    Thread.new do
      Poll.with_connection do
        row = { account_id:, status_id:, options: ['One, two', 'Three'], cached_tallies: [1, 2], expires_at: 1.hour.from_now }
        Poll.insert_all!([row], returning: %w(id)).rows.sole.sole
      end
    end.value
  end

  def expect_no_rails_access
    expect(@rails_checkouts).to eq(0)
    expect(rails_sql).to be_empty
  end

  def expect_final_webhook(status, pg_status = nil)
    expect(final_webhooks).to eq([['status.updated', 'Status', status.id, pg_status]])
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', status.id)
  end
end
