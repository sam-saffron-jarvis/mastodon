# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostStatusService::ImmediateCreation, :clean_committed_records, use_transactional_tests: false do
  subject(:create_pending) { described_class.send(:create_pending_quote, draft, target, true) }

  let(:pool) { Status.connection_pool }
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:attributes) do
    { text: '  A local quote  ', visibility: :public, sensitive: false, spoiler_text: '', language: 'en',
      media_attachments: [], ordered_media_attachment_ids: [], rate_limit: true }
  end
  let(:draft) { described_class.send(:build_quote_draft, account, attributes) }
  let(:limiter) { draft.rate_limiter(account, family: :statuses) }
  let(:queries) { NativeStatusCreationQueries }
  let(:grants) { Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_pending_creation) }

  around do |example|
    ClimateControl.modify(QSQL_QUOTE_STANDALONE_PENDING_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    pool.with_connection do
      [Status, Account, Quote, Conversation, AccountStat, Tag].each do |model|
        model.load_schema
        model.primary_key
      end
      target.account
      draft
    end
    pool.release_connection
  end

  it 'admits the ordinary local quote draft to the pending sidecar' do
    phase = PostStatusService::StandalonePendingQuote.new(draft, target)
    declines = []
    trace = TracePoint.new(:return, :b_return) do |event|
      next unless event.self.equal?(phase) && !event.return_value && event.path.end_with?('/standalone_pending_quote.rb')

      next if event.event == :b_return && !(event.method_id == :stock_callbacks? && event.binding.local_variable_defined?(:filter))

      detail = %i[model table filter files].filter_map do |name|
        next unless event.binding.local_variable_defined?(name)

        value = event.binding.local_variable_get(name)
        "#{name}=#{value.is_a?(Module) ? value.name : value.inspect}"
      end
      declines << "#{event.method_id}:#{event.lineno} #{detail.join(' ')}"
    end
    admitted = trace.enable { phase.send(:supported?) }

    expect(admitted).to be(true), "Pending admission declined:\n#{declines.join("\n")}"
  end

  it 'commits the pending quote with its status and linked conversation before the webhook or post-commit writes', :aggregate_failures do
    remaining = remaining_rate
    observing_commit = false
    allow(pool).to receive(:checkout).and_wrap_original do |checkout, *args|
      raise 'pending quote checked out a Rails connection' unless observing_commit

      checkout.call(*args)
    end
    [queries::InsertRootConversation, queries::InsertPlainStatus].each { |query| expect_write(query) }
    expect(limiter).to receive(:record!).once.ordered.and_call_original
    expect_write(queries::LinkRootConversation.variant(:timestamp))
    expect_write(queries::InsertPendingQuote)
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', anything).once.ordered.and_wrap_original do |enqueue, *args|
      observing_commit = true
      # A separate connection must be able to see all three committed rows.
      pool.with_connection(prevent_permanent_checkout: true) do
        stored = Status.find(args.last)
        expect(stored.quote).to have_attributes(state: 'pending', quoted_status_id: target.id)
        expect(stored.conversation).to have_attributes(parent_status_id: stored.id, parent_account_id: account.id)
        expect(stored.uri).to be_nil
        expect(AccountStat.find_by(account_id: account.id)&.statuses_count.to_i).to eq(0)
      end
      expect(remaining_rate).to eq(remaining - 1)
      enqueue.call(*args)
    ensure
      observing_commit = false
    end
    expect(queries::IncrementAccountStatusCount).to receive(:call).once.ordered.and_call_original
    expect(queries::StoreLocalUri).to receive(:call).once.ordered.and_call_original
    expect(ActivityTracker).to receive(:increment).with('activity:statuses:local').once.ordered.and_call_original

    quote = create_pending

    expect(quote).to be_persisted.and be_pending
    expect(quote.status).to equal(draft)
    expect(quote.quoted_status).to equal(target)
    expect(quote.account).to equal(account)
    expect(draft.quote).to equal(quote)
    expect(account.association(:statuses).target).to include(draft)
    expect(draft.conversation.parent_status).to equal(draft)
    expect(draft.conversation.parent_account).to equal(account)
    expect(quote.saved_change_to_status_id).to eq([nil, draft.id])
    expect(draft.saved_change_to_id).to eq([nil, draft.id])
    expect(draft.conversation.saved_change_to_parent_status_id).to eq([nil, draft.id])
    expect(draft).to have_attributes(text: 'A local quote', uri: be_present)
    expect([quote, draft, draft.conversation]).to all(satisfy { |record| !record.has_changes_to_save? })
    expect(pool.active_connection?).to be_falsey
  end

  it 'uses the stock status validation and never enqueues a webhook for a rejected draft', :aggregate_failures do
    draft.text = 'a' * (StatusLengthValidator::MAX_CHARS + 1)
    expect_no_commit_effects
    expect(limiter).not_to receive(:record!)
    expect(queries::InsertPlainStatus).not_to receive(:call)
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Quote, allowed_writes: grants).once.and_call_original

    # Quote.create is non-bang; Quote's default belongs-to autosave does not
    # abort on an invalid status, so status_id ultimately fails NOT NULL.
    expect { create_pending }.to raise_error(ActiveRecord::NotNullViolation)
    expect(draft.errors[:text]).to include(I18n.t('statuses.over_character_limit', max: StatusLengthValidator::MAX_CHARS))
    expect(draft).to be_new_record
  end

  it 'rolls back all rows, restores the draft, and reverses the rate record on a pre-COMMIT failure', :aggregate_failures do
    before = row_counts
    remaining = remaining_rate
    expect_no_commit_effects
    expect(queries::InsertPendingQuote).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds)
      expect(remaining_rate).to eq(remaining - 1)
      raise IOError, 'quote insert result unavailable before commit'
    end

    expect { create_pending }.to raise_error(IOError, /before commit/)

    expect(row_counts).to eq(before)
    expect(draft).to be_new_record
    expect(draft.id).to be_nil
    expect(remaining_rate).to eq(remaining)
  end

  it 'does not replay, reverse the rate record, or run commit effects after a lost acknowledgement', :aggregate_failures do
    remaining = remaining_rate
    expect_no_commit_effects
    expect(limiter).not_to receive(:rollback!)
    expect(Quote).not_to receive(:create)
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Quote, allowed_writes: grants).once.and_wrap_original do |with, **options, &save|
      with.call(**options) do |db|
        allow(db.pg).to receive(:exec).and_call_original
        expect(db.pg).to receive(:exec).with('COMMIT').once.and_wrap_original do |exec, sql, &result|
          exec.call(sql, &result)
          raise PG::ConnectionBad, "simulated loss of pending quote commit acknowledgement\n"
        end
        save.call(db)
      end
    end

    expect { create_pending }.to raise_error(ActiveRecord::ConnectionFailed, /loss of pending quote commit acknowledgement/)

    expect(Quote.find_by!(status_id: draft.id)).to be_pending
    expect(draft.reload.uri).to be_nil
    expect(remaining_rate).to eq(remaining - 1)
  end

  it 'leaves the committed pending rows alone if the webhook raises', :aggregate_failures do
    expect(Quote).not_to receive(:create)
    expect(TriggerWebhookWorker).to receive(:perform_async).once.and_raise(IOError, 'webhook enqueue failed')
    expect(queries::IncrementAccountStatusCount).not_to receive(:call)
    expect(queries::StoreLocalUri).not_to receive(:call)
    expect(limiter).not_to receive(:rollback!)

    expect { create_pending }.to raise_error(IOError, /webhook enqueue failed/)

    expect(Quote.find_by!(status_id: draft.id)).to be_pending
    expect(draft.reload.uri).to be_nil
  end

  it 'uses the original create when the experiment is off' do
    expect_no_sidecar

    ClimateControl.modify(QSQL_QUOTE_STANDALONE_PENDING_EXPERIMENT: nil) do
      expect(create_pending).to be_pending.and be_persisted
    end
  end

  it 'joins an enclosing Rails transaction rather than committing independently', :aggregate_failures do
    expect_no_sidecar
    before = row_counts
    Status.transaction do
      expect(create_pending).to be_pending.and be_persisted
      raise ActiveRecord::Rollback
    end
    expect(row_counts).to eq(before)
  end

  it 'uses the original transaction with an additional create callback' do
    callback = -> { raise 'expected Rails transaction' unless Quote.current_transaction.open? }
    Quote.after_create(callback)
    expect_no_sidecar

    expect(create_pending).to be_pending.and be_persisted
  ensure
    Quote.skip_callback(:create, :after, callback) if callback
  end

  def expect_write(query)
    expect(query).to receive(:call).once.ordered.and_wrap_original do |write, db, **binds|
      expect(pool.active_connection?).to be_falsey
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      write.call(db, **binds)
    end
  end

  def expect_no_sidecar
    expect(Qsql.direct_source).not_to receive(:with).with(connection_owner: Quote, allowed_writes: grants)
    expect(Quote).to receive(:create).once.and_call_original
  end

  def expect_no_commit_effects
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(queries::IncrementAccountStatusCount).not_to receive(:call)
    expect(queries::StoreLocalUri).not_to receive(:call)
    expect(ActivityTracker).not_to receive(:increment).with('activity:statuses:local')
  end

  def row_counts
    pool.with_connection(prevent_permanent_checkout: true) { [Status.count, Conversation.count, Quote.count] }
  end

  def remaining_rate
    Integer(limiter.to_headers.fetch('X-RateLimit-Remaining'))
  end
end
