# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Standalone quote counter', :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:quote) { Quote.create!(status:, quoted_status: target) }
  let(:pool) { StatusStat.connection_pool }
  let(:acceptance_grants) { Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_acceptance) }
  let(:counter_grants) { Rails.application.config.x.qsql_direct_write_grants.fetch(:quote_counter) }
  let(:sample) { NativeStatusCreationQueries::ParentStatusStat }
  let(:insert) { NativeStatusCreationQueries::InsertQuoteTargetStat.variant }
  let(:update) { NativeStatusCreationQueries::UpdateQuoteTargetStat.variant(:updated_at) }

  around do |example|
    ClimateControl.modify(QSQL_QUOTE_STANDALONE_ACCEPTANCE_EXPERIMENT: '1', QSQL_QUOTE_STANDALONE_COUNTER_EXPERIMENT: '1') { example.run }
  end

  before do
    allow(HomeTimelineDatabase).to receive(:direct_available?).and_return(true)
    allow(Qsql.direct_source).to receive(:with).and_call_original
    quote.status.account
    quote.quoted_status.account
    target.association(:status_stat).reset
    # Production preloads this model's schema and primary key at boot.
    StatusStat.load_schema
    StatusStat.primary_key
    pool.release_connection
  end

  it 'releases acceptance before sampling, independently commits the insert, then deletes both caches without a Rails checkout', :aggregate_failures do
    acceptance_released = counter_committed = counter_released = false
    expect(pool).not_to receive(:checkout)
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Quote, allowed_writes: acceptance_grants).once.ordered.and_wrap_original do |with, **options, &acceptance|
      with.call(**options, &acceptance).tap { acceptance_released = true }
    end
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: StatusStat, allowed_writes: counter_grants).once.ordered.and_wrap_original do |with, **options, &counter|
      expect(acceptance_released).to be(true)
      with.call(**options) do |db|
        allow(db.pg).to receive(:exec).and_call_original
        expect(db.pg).to receive(:exec).with('COMMIT').once.and_wrap_original do |exec, sql, &result|
          exec.call(sql, &result).tap { counter_committed = true }
        end
        counter.call(db)
      end.tap { counter_released = true }
    end
    expect(sample).to receive(:call).with(anything, status_id: target.id).once.ordered.and_wrap_original do |read, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      read.call(db, **binds)
    end
    expect(insert).to receive(:call).once.ordered.and_wrap_original do |write, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(binds).to include(status_id: target.id, quotes_count: 1)
      write.call(db, **binds)
    end
    expect_cache_deletion { expect(counter_committed && counter_released).to be(true) }

    quote.accept!(native_sql: true)

    expect(quote).to be_accepted
    expect(target.status_stat).to be_persisted
    expect(target.status_stat.saved_change_to_quotes_count).to eq([0, 1])
    expect(target.quotes_count).to eq(1)
  end

  it 'updates the loaded, clamped count by its primary key without resampling', :aggregate_failures do
    row = StatusStat.create!(status: target, quotes_count: -3)
    target.association(:status_stat).reset
    snapshot = target.status_stat
    StatusStat.where(id: row.id).update_all(quotes_count: 8)
    pool.release_connection
    expect(pool).not_to receive(:checkout)
    expect(sample).not_to receive(:call)
    expect(insert).not_to receive(:call)
    expect(update).to receive(:call).with(anything, id: row.id, quotes_count: 1, updated_at: kind_of(Time)).once.and_call_original

    travel(1.minute) { quote.accept!(native_sql: true) }

    expect(target.status_stat).to equal(snapshot)
    expect(snapshot.saved_change_to_quotes_count).to eq([-3, 1])
  end

  it 'uses the Rails association query-cache entry rather than refreshing a known snapshot', :aggregate_failures do
    row = StatusStat.create!(status: target, quotes_count: 2)
    target.association(:status_stat).reset
    pool.release_connection
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: Quote, allowed_writes: acceptance_grants).and_wrap_original do |with, **options, &acceptance|
      with.call(**options, &acceptance).tap do
        expect(Status.find(target.id).quotes_count).to eq(2)
        Thread.new { StatusStat.with_connection { StatusStat.find(row.id).update_columns(quotes_count: 8) } }.value
        pool.release_connection
      end
    end
    expect(Qsql.direct_source).not_to receive(:with).with(connection_owner: StatusStat, allowed_writes: counter_grants)
    expect(sample).not_to receive(:call)
    expect(update).not_to receive(:call)

    StatusStat.cache { quote.accept!(native_sql: true) }

    expect(row.reload.quotes_count).to eq(3)
  end

  it 'leaves validation-time clamps to the Rails save', :aggregate_failures do
    row = StatusStat.create!(status: target, quotes_count: 2)
    row.update_columns(untrusted_favourites_count: -3)
    target.association(:status_stat).reset
    pool.release_connection
    expect(update).not_to receive(:call)
    expect(insert).not_to receive(:call)

    quote.accept!(native_sql: true)

    expect(row.reload).to have_attributes(quotes_count: 3, untrusted_favourites_count: 0)
  end

  it 'persists extra dirty columns on the loaded stat via Rails', :aggregate_failures do
    row = StatusStat.create!(status: target, quotes_count: 2)
    target.association(:status_stat).reset
    target.status_stat.replies_count = 7
    pool.release_connection
    expect(Qsql.direct_source).not_to receive(:with).with(connection_owner: StatusStat, allowed_writes: counter_grants)
    expect(sample).not_to receive(:call)
    expect(update).not_to receive(:call)
    expect(insert).not_to receive(:call)

    quote.accept!(native_sql: true)

    expect(row.reload).to have_attributes(quotes_count: 3, replies_count: 7)
  end

  it 'leaves scoped writes to Rails rather than updating by id alone', :aggregate_failures do
    row = StatusStat.create!(status: target, quotes_count: 2)
    target.status_stat
    pool.release_connection
    expect(Qsql.direct_source).not_to receive(:with).with(connection_owner: StatusStat, allowed_writes: counter_grants)

    StatusStat.where(id: -1).scoping(all_queries: true) { quote.accept!(native_sql: true) }

    expect(quote.reload).to be_accepted
    expect(row.reload.quotes_count).to eq(2)
  end

  it 'does not recreate a sampled row deleted before the update', :aggregate_failures do
    row = StatusStat.create!(status: target, quotes_count: 2)
    target.association(:status_stat).reset
    pool.release_connection
    expect(update).to receive(:call).once.and_wrap_original do |write, db, **binds|
      Thread.new { StatusStat.with_connection { StatusStat.where(id: row.id).delete_all } }.value
      expect(write.call(db, **binds)).to eq(0)
      0
    end
    expect(insert).not_to receive(:call)
    expect_cache_deletion

    travel(1.minute) { quote.accept!(native_sql: true) }

    expect(quote.reload).to be_accepted
    expect(StatusStat.exists?(status_id: target.id)).to be(false)
  end

  it 'does not upsert or replay a conflicting first insert', :aggregate_failures do
    expect(insert).to receive(:call).once.and_wrap_original do |write, db, **binds|
      Thread.new { StatusStat.with_connection { StatusStat.create!(status_id: target.id, quotes_count: 8) } }.value
      write.call(db, **binds)
    end
    expect(update).not_to receive(:call)
    expect_no_cache_deletion

    expect { quote.accept!(native_sql: true) }.to raise_error(ActiveRecord::RecordNotUnique)

    expect(quote.reload).to be_accepted
    expect(StatusStat.find_by!(status_id: target.id).quotes_count).to eq(8)
  end

  it 'rolls back only the counter and restores the new stat when the write result is lost', :aggregate_failures do
    expect(insert).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds)
      raise IOError, 'lost counter write result'
    end
    expect_no_cache_deletion

    expect { quote.accept!(native_sql: true) }.to raise_error(IOError, 'lost counter write result')

    expect(quote.reload).to be_accepted
    expect(target.status_stat).to be_new_record
    expect(target.status_stat.id).to be_nil
    expect(target.status_stat.changes_to_save.fetch('quotes_count')).to eq([0, 1])
    expect(StatusStat.exists?(status_id: target.id)).to be(false)
  end

  it 'does not replay the counter or delete caches after losing COMMIT acknowledgement', :aggregate_failures do
    expect(insert).to receive(:call).once.and_call_original
    expect_no_cache_deletion
    expect(Qsql.direct_source).to receive(:with).with(connection_owner: StatusStat, allowed_writes: counter_grants).once.and_wrap_original do |with, **options, &counter|
      with.call(**options) do |db|
        allow(db.pg).to receive(:exec).and_call_original
        expect(db.pg).to receive(:exec).with('COMMIT').once.and_wrap_original do |exec, sql, &result|
          exec.call(sql, &result)
          raise PG::ConnectionBad, "lost counter commit acknowledgement\n"
        end
        counter.call(db)
      end
    end

    expect { quote.accept!(native_sql: true) }.to raise_error(ActiveRecord::ConnectionFailed, /lost counter commit acknowledgement/)

    expect(quote.reload).to be_accepted
    expect(target.status_stat).to be_persisted
    expect(StatusStat.find_by!(status_id: target.id).quotes_count).to eq(1)
  end

  def expect_cache_deletion
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).to receive(:delete).with("v3:statuses/#{status.id}").once.ordered.and_wrap_original do |delete, key|
      yield if block_given?
      delete.call(key)
    end
    expect(Rails.cache).to receive(:delete).with("statuses/show:v3:statuses/#{status.id}").once.ordered.and_call_original
  end

  def expect_no_cache_deletion
    allow(Rails.cache).to receive(:delete).and_call_original
    expect(Rails.cache).not_to receive(:delete).with("v3:statuses/#{status.id}")
    expect(Rails.cache).not_to receive(:delete).with("statuses/show:v3:statuses/#{status.id}")
  end
end
