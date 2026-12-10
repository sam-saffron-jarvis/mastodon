# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quote, :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:quote) { described_class.create!(status:, quoted_status: target) }
  let(:pool) { described_class.connection_pool }
  let(:acceptance_query) { NativeStatusCreationQueries::AcceptPendingQuote }
  let(:timestamped_query) { acceptance_query.variant(:updated_at) }
  let(:grants) { Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_acceptance) }

  around do |example|
    ClimateControl.modify(QSQL_QUOTE_STANDALONE_ACCEPTANCE_EXPERIMENT: '1') { example.run }
  end

  before do
    # Only emulate the production gate. The scoped writer and its transaction
    # are the actual sidecar, against committed fixtures.
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    quote.status.account
    quote.quoted_status.account
    pool.release_connection
  end

  it 'commits the row without a Rails lease, then runs the existing counter and deletes both caches once', :aggregate_failures do
    time = Time.current.change(usec: 123_456) + 1.minute
    allow(pool).to receive(:checkout).and_call_original
    expect(timestamped_query).to receive(:call).with(anything, id: quote.id, updated_at: time.utc).once.ordered.and_wrap_original do |update, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(pool.active_connection?).to be_falsey
      expect(pool).not_to have_received(:checkout)
      update.call(db, **binds)
    end
    expect(target).to receive(:increment_count!).with(:quotes_count).once.ordered.and_wrap_original do |increment, key|
      expect(pool.active_connection).not_to be_transaction_open
      expect(described_class.find(quote.id)).to be_accepted
      increment.call(key)
    end
    expect_cache_deletion

    travel_to(time, with_usec: true) { quote.accept!(native_sql: true) }

    expect(quote.saved_change_to_state).to eq(%w(pending accepted))
    expect(quote.saved_change_to_updated_at.last).to eq(time)
    expect(quote).not_to have_changes_to_save
    expect(quote.reload.updated_at).to eq(time)
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'uses the state-only query when Rails does not mark updated_at dirty', :aggregate_failures do
    last_update = quote.updated_at
    expect(acceptance_query.variant).to receive(:call).with(anything, id: quote.id).once.and_call_original
    expect(timestamped_query).not_to receive(:call)

    travel_to(last_update, with_usec: true) { quote.accept!(native_sql: true) }

    expect(quote.saved_changes.keys).to eq(['state'])
    expect(quote.reload.updated_at).to eq(last_update)
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'surfaces a stock validation failure without a row write, counter, or cache deletion', :aggregate_failures do
    target.update!(visibility: :private)
    pool.release_connection
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: described_class, allowed_writes: grants).once.and_call_original
    expect(timestamped_query).not_to receive(:call)
    expect(acceptance_query.variant).not_to receive(:call)
    expect(target).not_to receive(:increment_count!)
    expect_no_cache_deletion

    expect { quote.accept!(native_sql: true) }.to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record).to equal(quote) }

    expect(quote.errors.of_kind?(:quoted_status_id, :visibility_mismatch)).to be(true)
    expect(quote.state_change_to_be_saved).to eq(%w(pending accepted))
    expect(described_class.find(quote.id)).to be_pending
  end

  it 'keeps Rails dirty-state and cache behavior when the update affects zero rows', :aggregate_failures do
    described_class.where(id: quote.id).delete_all
    pool.release_connection
    expect(timestamped_query).to receive(:call).once.ordered.and_call_original
    expect(target).not_to receive(:increment_count!)
    expect_cache_deletion

    travel(1.minute) { quote.accept!(native_sql: true) }

    expect(quote.saved_change_to_state).to eq(%w(pending accepted))
    expect(quote).not_to have_changes_to_save
    expect(described_class.exists?(quote.id)).to be(false)
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'rolls back a failed UPDATE without replaying or running commit effects', :aggregate_failures do
    expect(timestamped_query).to receive(:call).once.and_wrap_original do |update, db, **binds|
      update.call(db, **binds)
      raise IOError, 'lost the update result before commit'
    end
    expect(target).not_to receive(:increment_count!)
    expect_no_cache_deletion

    travel(1.minute) do
      expect { quote.accept!(native_sql: true) }.to raise_error(IOError, /lost the update result/)
    end

    expect(quote.state_change_to_be_saved).to eq(%w(pending accepted))
    expect(described_class.find(quote.id)).to be_pending
  end

  it 'does not replay the update, run the counter, or delete caches after lost COMMIT acknowledgement', :aggregate_failures do
    expect(timestamped_query).to receive(:call).once.and_call_original
    expect(target).not_to receive(:increment_count!)
    expect_no_cache_deletion
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: described_class, allowed_writes: grants).once.and_wrap_original do |with, **options, &save|
      with.call(**options) do |db|
        allow(db.pg).to receive(:exec).and_call_original
        expect(db.pg).to receive(:exec).with('COMMIT').once.and_wrap_original do |exec, sql, &result|
          exec.call(sql, &result)
          raise PG::ConnectionBad, "simulated loss of acknowledgement\n"
        end
        save.call(db)
      end
    end

    travel(1.minute) do
      expect { quote.accept!(native_sql: true) }.to raise_error(ActiveRecord::ConnectionFailed, /simulated loss/)
    end

    expect(quote.saved_change_to_state).to eq(%w(pending accepted))
    expect(described_class.find(quote.id)).to be_accepted
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'keeps the original path when the opt-in is disabled' do
    expect_no_sidecar_write

    ClimateControl.modify(QSQL_QUOTE_STANDALONE_ACCEPTANCE_EXPERIMENT: nil) { quote.accept!(native_sql: true) }

    expect(quote.reload).to be_accepted
  end

  it 'keeps the original path in an enclosing Rails transaction' do
    expect_no_sidecar_write

    described_class.transaction do
      quote.accept!(native_sql: true)
      raise ActiveRecord::Rollback
    end

    expect(quote.reload).to be_pending
  end

  it 'keeps the original path with an extra callback', :aggregate_failures do
    expect_no_sidecar_write
    callback = -> { raise 'after_update must run inside the Rails transaction' unless Quote.current_transaction.open? }
    described_class.after_update(callback)

    quote.accept!(native_sql: true)

    expect(quote.reload).to be_accepted
    expect(target.reload.quotes_count).to eq(1)
  ensure
    described_class.skip_callback(:update, :after, callback) if callback
  end

  def expect_no_sidecar_write
    expect(Qsql.direct_source).not_to receive(:with).with(connection_owner: described_class, allowed_writes: grants)
  end

  def expect_cache_deletion
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with("v3:statuses/#{status.id}").once.ordered.and_call_original
    expect(Rails.cache).to receive(:delete).with("statuses/show:v3:statuses/#{status.id}").once.ordered.and_call_original
  end

  def expect_no_cache_deletion
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).not_to receive(:delete).with("v3:statuses/#{status.id}")
    expect(Rails.cache).not_to receive(:delete).with("statuses/show:v3:statuses/#{status.id}")
  end
end
