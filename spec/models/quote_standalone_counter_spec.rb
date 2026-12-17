# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Counter, :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:quote) { Quote.new(status:, quoted_status: target).tap(&:save!) }
  let(:sample) { StatusGraphQueries::StatusStatForStatus }
  let(:insert) { StatusGraphQueries::InsertStatusStat }
  let(:update) { StatusGraphQueries::UpdateStatusStat }

  before do
    expect(ApplicationRecord.lease_connection.open_transactions).to eq(0), 'quote counter examples require committed fixtures'
    quote
  end

  it 'samples after the quote commits, independently commits the counter insert, then invalidates both caches', :aggregate_failures do
    expect(sample).to receive(:call).with(anything, status_id: target.id).once.ordered.and_wrap_original do |read, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_IDLE)
      expect(independently { |connection| Quotes::Queries::FindQuote.call(connection, id: quote.id) }.state).to eq(1)
      read.call(db, **binds)
    end
    expect(insert).to receive(:call).once.ordered.and_wrap_original do |write, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(binds).to include(status_id: target.id, quotes_count: 1)
      write.call(db, **binds)
    end
    expect_cache_deletion { expect(committed_count).to eq(1) }

    quote.accept!

    expect(quote.reload).to be_accepted
    expect(target.status_stat).to be_persisted
    expect(target.status_stat.status).to equal(target)
    expect(target.quotes_count).to eq(1)
  end

  it 'updates the loaded, clamped count by its primary key without resampling or overwriting an unrelated row', :aggregate_failures do
    row = StatusFixture.counts(StatusStat.new(status: target), quotes_count: -3)
    unrelated = StatusFixture.counts(StatusStat.new(status: Fabricate(:status)), quotes_count: 10)
    snapshot = target.status_stat
    StatusFixture.raw_counts(StatusStat.find(row.id), quotes_count: 8)
    expect(sample).not_to receive(:call)
    expect(insert).not_to receive(:call)
    expect(update).to receive(:call).with(anything, hash_including(id: row.id, quotes_count: 1, write_quotes_count: true)).once.and_call_original

    quote.accept!

    expect(target.status_stat).to equal(snapshot)
    expect(snapshot).not_to be_changed
    expect(snapshot.quotes_count).to eq(1)
    expect(row.reload.quotes_count).to eq(1)
    expect(unrelated.reload.quotes_count).to eq(10)
  end

  it 'samples a stat committed independently after acceptance rather than using a stale count', :aggregate_failures do
    observed = false
    allow(sample).to receive(:call).with(anything, status_id: target.id).and_wrap_original do |read, db, **binds|
      next read.call(db, **binds) if observed

      observed = true
      independently(allowed_writes: [insert.label]) { |connection| insert.call(connection, **stat_binds(quotes_count: 8)) }
      read.call(db, **binds)
    end

    quote.accept!

    expect(observed).to be(true)
    expect(committed_count).to eq(9)
  end

  it 'persists validation-time clamps on the sampled stat', :aggregate_failures do
    row = StatusFixture.counts(StatusStat.new(status: target), quotes_count: 2)
    StatusFixture.raw_counts(row, untrusted_favourites_count: -3)
    target.reset_status_stat
    expect(update).to receive(:call).with(anything, hash_including(id: row.id, untrusted_favourites_count: 0, write_untrusted_favourites_count: true)).once.and_call_original

    quote.accept!

    expect(row.reload).to have_attributes(quotes_count: 3, untrusted_favourites_count: 0)
  end

  it 'persists extra dirty columns on the loaded stat without overwriting unrelated changes', :aggregate_failures do
    row = StatusFixture.counts(StatusStat.new(status: target), quotes_count: 2)
    target.status_stat.replies_count = 7
    StatusFixture.raw_counts(StatusStat.find(row.id), favourites_count: 5)
    expect(sample).not_to receive(:call)

    quote.accept!

    expect(target.status_stat).to have_attributes(quotes_count: 3, replies_count: 7, favourites_count: 0)
    expect(row.reload).to have_attributes(quotes_count: 3, replies_count: 7, favourites_count: 5)
  end

  it 'does not touch the sampled stat when the decrement is already clamped at zero', :aggregate_failures do
    stat = StatusFixture.counts(StatusStat.new(status: target), quotes_count: 0)
    updated_at = stat.updated_at
    expect(update).not_to receive(:call)

    travel(1.minute) { quote.reject! }

    expect(quote.reload).to be_rejected
    expect(stat.reload).to have_attributes(quotes_count: 0, updated_at: updated_at)
  end

  it 'does not recreate a sampled row deleted before the update', :aggregate_failures do
    row = StatusFixture.counts(StatusStat.new(status: target), quotes_count: 2)
    target.reset_status_stat
    expect(update).to receive(:call).once.and_wrap_original do |write, db, **binds|
      on_separate_database_connection(ApplicationRecord) do
        ApplicationRecord.transaction do
          ApplicationRecord.lease_connection.execute("SET LOCAL lock_timeout = '2s'")
          StatusFixture.remove_counts(row)
        end
      end
      write.call(db, **binds).tap { |result| expect(result).to be_nil }
    end
    expect(insert).not_to receive(:call)
    expect_cache_deletion

    quote.accept!

    expect(quote.reload).to be_accepted
    expect(committed_count).to be_nil
    expect(target.status_stat).not_to be_changed
  end

  it 'does not upsert or replay a conflicting first insert', :aggregate_failures do
    allow(insert).to receive(:call).with(anything, hash_including(quotes_count: 8)).and_call_original
    expect(insert).to receive(:call).with(anything, hash_including(quotes_count: 1)).once.and_wrap_original do |write, db, **binds|
      independently(allowed_writes: [insert.label]) { |connection| insert.call(connection, **stat_binds(quotes_count: 8)) }
      write.call(db, **binds)
    end
    expect(update).not_to receive(:call)
    expect_no_cache_deletion

    expect { quote.accept! }.to raise_error(ActiveRecord::RecordNotUnique)

    expect(quote.reload).to be_accepted
    expect(committed_count).to eq(8)
  end

  it 'rolls back only the counter and leaves the unpersisted stat after a failed write', :aggregate_failures do
    expect(insert).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds)
      raise IOError, 'lost counter write result'
    end
    expect_no_cache_deletion

    expect { quote.accept! }.to raise_error(IOError, 'lost counter write result')

    expect(quote.reload).to be_accepted
    expect(target.status_stat).to be_new_record
    expect(target.status_stat.id).to be_nil
    expect(target.status_stat.quotes_count).to eq(1)
    expect(committed_count).to be_nil
  end

  it 'does not replay or invalidate caches after losing the counter COMMIT acknowledgement', :aggregate_failures do
    insert_returned = false
    expect(insert).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds).tap { insert_returned = true }
    end
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      if insert_returned
        insert_returned = false
        raise ActiveRecord::ConnectionFailed, 'lost counter COMMIT acknowledgement'
      end
    end
    expect_no_cache_deletion

    expect { quote.accept! }.to raise_error(ActiveRecord::ConnectionFailed, /lost counter COMMIT acknowledgement/)

    expect(quote.reload).to be_accepted
    expect(committed_count).to eq(1)
  end

  def stat_binds(quotes_count:)
    now = Time.current.getutc.floor(6)
    { status_id: target.id, quotes_count:, replies_count: 0, reblogs_count: 0, favourites_count: 0,
      untrusted_favourites_count: nil, untrusted_reblogs_count: nil, created_at: now, updated_at: now }
  end

  def independently(allowed_writes: nil, &block)
    Qsql.direct_source.with(connection_owner: ApplicationRecord, allowed_writes: allowed_writes) do |db|
      if allowed_writes
        db.transaction do
          db.pg.exec("SET LOCAL lock_timeout = '2s'").clear
          block.call(db)
        end
      else
        block.call(db)
      end
    end
  end

  def committed_count
    ApplicationRecord.with_connection do |connection|
      connection.select_value("SELECT quotes_count FROM status_stats WHERE status_id = #{connection.quote(target.id)}")
    end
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
