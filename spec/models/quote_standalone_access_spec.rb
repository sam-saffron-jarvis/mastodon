# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quote, :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:quote) { described_class.create!(status:, quoted_status: Fabricate(:status)) }
  let(:quotee) { quote.quoted_account }
  let(:pool) { Mention.connection_pool }
  let(:pair_query) { NativeStatusCreationQueries::QuoteSilentMentionExists }
  let(:insert) { NativeStatusCreationQueries::InsertQuoteSilentMention }
  let(:pair) { Mention.where(account_id: quotee.id, status_id: status.id) }
  let(:grants) { Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_silent_access) }

  before do
    # Use the real scoped sidecar lease, with the production metadata warmup
    # equivalent. Only the availability check normally tied to Rails.env is stubbed.
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    quotee
    Mention.load_schema
    pool.release_connection
  end

  it 'validates, inserts, and commits on the scoped sidecar without a Rails checkout', :aggregate_failures do
    status.mentions.load
    pool.release_connection
    allow(pool).to receive(:checkout).and_call_original
    time = Time.current.change(usec: 123_456)
    expect(pair_query).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, limit: 1).once.ordered.and_wrap_original do |select, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      select.call(db, **binds)
    end
    expect(insert).to receive(:call).with(anything, account_id: quotee.id, status_id: status.id, created_at: time.utc, updated_at: time.utc).once.ordered.and_call_original
    watch_commit do |exec, sql, block|
      expect(status.mentions.target.sole).to be_persisted
      exec.call(sql, &block)
    end

    mention = travel_to(time, with_usec: true) { trace_silent_access { quote.ensure_quoted_access(native_sql: true) } }

    expect(@silent_access_trace).to include([:create_standalone, 50, true])
    expect(pool).not_to have_received(:checkout)
    expect(quote).to be_pending
    expect(status.mentions).to be_loaded
    expect(status.mentions.target.sole).to equal(mention)
    expect(mention.status).to equal(status)
    expect(mention.account).to equal(quotee)
    expect(mention).to be_previously_new_record
    expect(mention.saved_change_to_silent).to eq([false, true])
    expect(mention).not_to have_changes_to_save
    expect(pair.sole).to have_attributes(id: mention.id, silent: true, created_at: time, updated_at: time)
  end

  it 'honors a stock cached positive validation result without an INSERT', :aggregate_failures do
    active = status.mentions.create!(account: quotee)
    expect(pair_query).not_to receive(:call)
    expect(insert).not_to receive(:call)
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Mention, allowed_writes: grants).once.and_call_original

    Mention.cache do
      expect(pair.exists?).to be(true)
      pool.release_connection
      expect(quote.ensure_quoted_access(native_sql: true)).to be_nil
      expect(pool.active_connection?).to be_falsey
    end

    expect(status.mentions.target.sole).to equal(active)
    expect(pair.sole).not_to be_silent
  end

  it 'lets a late active mention win the unique index after the validation SELECT', :aggregate_failures do
    expect(pair_query).to receive(:call).once.ordered.and_wrap_original do |select, db, **binds|
      select.call(db, **binds).tap do |rows|
        expect(rows).to be_empty
        commit_active_mention
      end
    end
    expect(insert).to receive(:call).once.ordered.and_call_original

    expect(quote.ensure_quoted_access(native_sql: true)).to be_nil

    expect(status.mentions.target).to be_empty
    expect(pair.sole).not_to be_silent
  end

  it 'uses a stock cached miss for the INSERT race and invalidates it on rollback', :aggregate_failures do
    expect(pair_query).not_to receive(:call)
    expect(insert).to receive(:call).once.and_call_original

    Mention.cache do
      expect(pair.exists?).to be(false)
      pool.release_connection
      commit_active_mention
      expect(quote.ensure_quoted_access(native_sql: true)).to be_nil
      expect(pool.active_connection?).to be_falsey
      expect(pair.exists?).to be(true)
    end

    expect(status.mentions.target).to be_empty
    expect(pair.sole).not_to be_silent
  end

  it 'does not replay an INSERT after losing COMMIT acknowledgement', :aggregate_failures do
    expect(pair_query).to receive(:call).once.and_call_original
    expect(insert).to receive(:call).once.and_call_original
    watch_commit do |exec, sql, block|
      exec.call(sql, &block)
      raise PG::ConnectionBad, "simulated loss of acknowledgement\n"
    end

    expect { quote.ensure_quoted_access(native_sql: true) }.to raise_error(ActiveRecord::ConnectionFailed, /simulated loss/)

    expect(status.mentions.target.sole).to be_persisted
    expect(pair.sole.id).to eq(status.mentions.target.sole.id)
  end

  it 'leaves an unmarked quote on the Rails path' do
    expect_no_sidecar_write

    expect(quote.ensure_quoted_access).to be_silent
  end

  it 'joins an enclosing Rails transaction rather than opening a sidecar transaction' do
    expect_no_sidecar_write

    Mention.transaction do
      expect(quote.ensure_quoted_access(native_sql: true)).to be_silent
      raise ActiveRecord::Rollback
    end

    expect(pair).not_to exist
  end

  it 'leaves an already leased direct transaction untouched', :aggregate_failures do
    allow(Qsql.direct_source).to receive(:with).and_call_original
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Mention, allowed_writes: grants).once.and_call_original
    expect(Qsql.source).to receive(:with).with(connection_owner: Mention).at_least(:once).and_call_original

    Qsql.direct_source.with(connection_owner: Mention) do |db|
      db.transaction do
        expect(quote.ensure_quoted_access(native_sql: true)).to be_silent
        expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      end
    end
  end

  it 'keeps the Rails write guard in force' do
    expect_no_sidecar_write

    ActiveRecord::Base.while_preventing_writes do
      expect { quote.ensure_quoted_access(native_sql: true) }.to raise_error(ActiveRecord::ReadOnlyError)
    end
  end

  it 'preserves a customized Rails create callback', :aggregate_failures do
    expect_no_sidecar_write
    callback = -> { raise 'create callback must run inside the Rails transaction' unless Mention.current_transaction.open? }
    Mention.after_create(callback)

    expect(quote.ensure_quoted_access(native_sql: true)).to be_silent
    expect(pair.sole).to be_silent
  ensure
    Mention.skip_callback(:create, :after, callback) if callback
  end

  it 'defers to Rails when a current Mention scope is set' do
    expect_no_sidecar_write

    Mention.where(silent: true).scoping do
      expect(quote.ensure_quoted_access(native_sql: true)).to be_silent
    end
  end

  def trace_silent_access
    trace = TracePoint.new(:return) do |event|
      if event.path.end_with?('native_quote_access.rb') && %i(create_standalone standalone_pool? stock_create_callbacks? stock_collections? validation_key).include?(event.method_id)
        (@silent_access_trace ||= []) << [event.method_id, event.lineno, !event.return_value.nil? && event.return_value != false]
      end
    end
    trace.enable { yield }
  end

  def watch_commit
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Mention, allowed_writes: grants).once.and_wrap_original do |with, **options, &save|
      with.call(**options) do |db|
        allow(db.pg).to receive(:exec).and_call_original
        expect(db.pg).to receive(:exec).with('COMMIT').once.and_wrap_original do |exec, sql, &block|
          yield exec, sql, block
        end
        save.call(db)
      end
    end
  end

  def commit_active_mention
    attributes = { account_id: quotee.id, status_id: status.id, silent: false }
    Thread.new do
      pool.with_connection { Mention.insert_all!([attributes]) }
    end.value
  end

  def expect_no_sidecar_write
    expect(Qsql.direct_source).not_to receive(:with).with(connection_owner: Mention, allowed_writes: grants)
  end
end
