# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quote, :clean_committed_records, use_transactional_tests: false do
  let(:status) { Fabricate(:status) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let!(:quote) { described_class.new(status:, quoted_status: target).tap(&:save!) }
  let(:acceptance_query) { Quotes::Queries::UpdateQuote }

  it 'commits acceptance before the separate counter write and invalidates both caches once', :aggregate_failures do
    time = Time.current.change(usec: 123_456) + 1.minute
    expect(acceptance_query).to receive(:call).with(anything, hash_including(id: quote.id, columns: %w(state updated_at), state: 1, updated_at: time.utc)).once.ordered.and_wrap_original do |update, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      update.call(db, **binds)
    end
    expect(Quotes::Counter).to receive(:call).with(target, 1).once.ordered.and_wrap_original do |write, *args|
      expect(committed_quote.state).to eq(1)
      write.call(*args)
    end
    expect_cache_deletion

    travel_to(time, with_usec: true) { quote.accept! }

    expect(quote).to be_state_previously_changed
    expect(quote).not_to be_changed
    expect(committed_quote.updated_at).to eq(time)
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'does not write updated_at when it is not dirty', :aggregate_failures do
    last_update = quote.updated_at
    expect(acceptance_query).to receive(:call).with(anything, hash_including(id: quote.id, columns: ['state'], state: 1)).once.and_call_original

    travel_to(last_update, with_usec: true) { quote.accept! }

    expect(quote).to be_state_previously_changed
    expect(committed_quote.updated_at).to eq(last_update)
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'cannot accept a cross-author private target and does not write or invalidate caches', :aggregate_failures do
    StatusFixture.write_row(target, visibility: :private)
    expect(acceptance_query).not_to receive(:call)
    expect(Quotes::Counter).not_to receive(:call)
    expect_no_cache_deletion

    expect { quote.accept! }.to raise_error(ActiveRecord::RecordInvalid) { |error| expect(error.record).to equal(quote) }

    expect(quote.errors.of_kind?(:quoted_status_id, :visibility_mismatch)).to be(true)
    expect(quote.changes.fetch('state')).to eq([0, 1])
    expect(committed_quote.state).to eq(0)
  end

  it 'leaves independently persisted unrelated values intact', :aggregate_failures do
    other = described_class.find(quote.id)
    other.activity_uri = 'https://example.invalid/new-activity'
    other.save!
    expect(acceptance_query).to receive(:call).with(anything, hash_including(id: quote.id, columns: %w(state updated_at))).once.and_call_original

    travel(1.minute) { quote.accept! }

    expect(quote.activity_uri).to be_nil
    expect(committed_quote).to have_attributes(state: 1, activity_uri: 'https://example.invalid/new-activity')
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'handles a zero-row result without running the counter or restoring the deleted quote', :aggregate_failures do
    described_class.find(quote.id).destroy
    expect(acceptance_query).to receive(:call).once.ordered.and_wrap_original do |update, db, **binds|
      update.call(db, **binds).tap { |affected| expect(affected).to eq(0) }
    end
    expect(Quotes::Counter).not_to receive(:call)
    expect_cache_deletion

    travel(1.minute) { quote.accept! }

    expect(quote).to be_accepted
    expect(quote).to be_state_previously_changed
    expect(quote).not_to be_changed
    expect(committed_quote).to be_nil
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'rolls back a failed UPDATE without replay or commit effects', :aggregate_failures do
    expect(acceptance_query).to receive(:call).once.and_wrap_original do |update, db, **binds|
      update.call(db, **binds)
      raise IOError, 'lost the update result before commit'
    end
    expect(Quotes::Counter).not_to receive(:call)
    expect_no_cache_deletion

    expect { quote.accept! }.to raise_error(IOError, /lost the update result/)

    expect(quote.changes.fetch('state')).to eq([0, 1])
    expect(committed_quote.state).to eq(0)
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'does not replay the update, run the counter, or delete caches after lost COMMIT acknowledgement', :aggregate_failures do
    expect(acceptance_query).to receive(:call).once.and_call_original
    expect(Quotes::Counter).not_to receive(:call)
    expect_no_cache_deletion
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost acceptance COMMIT acknowledgement'
    end

    expect { quote.accept! }.to raise_error(ActiveRecord::ConnectionFailed, /lost acceptance COMMIT acknowledgement/)

    expect(quote).to be_state_previously_changed
    expect(committed_quote.state).to eq(1)
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'joins an enclosing transaction and defers the counter until its commit', :aggregate_failures do
    expect(Quotes::Counter).to receive(:call).with(target, 1).once.and_wrap_original do |write, *args|
      expect(committed_quote.state).to eq(1)
      write.call(*args)
    end

    ApplicationRecord.transaction do
      quote.accept!

      expect(described_class.find(quote.id)).to be_accepted
      expect(committed_quote.state).to eq(0)
      expect(target.quotes_count).to eq(0)
    end

    expect(target.reload.quotes_count).to eq(1)
  end

  it 'rolls back acceptance without running deferred counters', :aggregate_failures do
    expect(Quotes::Counter).not_to receive(:call)

    ApplicationRecord.transaction do
      quote.accept!
      expect(described_class.find(quote.id)).to be_accepted
      raise ActiveRecord::Rollback
    end

    expect(committed_quote.state).to eq(0)
    expect(quote).not_to be_state_previously_changed
    expect(quote.changes.fetch('state')).to eq([0, 1])
    expect(target.reload.quotes_count).to eq(0)
  end

  it 'can retry explicitly on the same quote after a confirmed rollback' do
    ApplicationRecord.transaction do
      quote.accept!
      raise ActiveRecord::Rollback
    end

    expect { quote.accept! }.to change { committed_quote.state }.from(0).to(1)
      .and change { target.reload.quotes_count }.from(0).to(1)
  end

  it 'restores the original write baseline when multiple writes roll back' do
    ApplicationRecord.transaction do
      quote.activity_uri = 'https://example.invalid/request'
      quote.save!
      quote.accept!
      raise ActiveRecord::Rollback
    end

    expect(quote.changes).to include('state' => [0, 1], 'activity_uri' => [nil, 'https://example.invalid/request'])
    expect(committed_quote).to have_attributes(state: 0, activity_uri: nil)
  end

  it 'does not write, recalculate, or invalidate caches when already accepted', :aggregate_failures do
    quote.accept!
    updated_at = quote.updated_at
    expect(acceptance_query).not_to receive(:call)
    expect(Quotes::Counter).not_to receive(:call)
    expect_no_cache_deletion

    travel(1.minute) { quote.accept! }

    expect(quote).not_to be_state_previously_changed
    expect(committed_quote).to have_attributes(state: 1, updated_at: updated_at)
    expect(target.reload.quotes_count).to eq(1)
  end

  it 'stores and refreshes an approval URI for a remote quote without incrementing twice', :aggregate_failures do
    remote = Fabricate(:status, account: Fabricate(:account, domain: 'example.invalid'))
    quote.quoted_status = remote
    quote.activity_uri = 'https://example.invalid/request'
    quote.save!
    quote.accept!(approval_uri: 'https://example.invalid/approval/1')
    expect(committed_quote.approval_uri).to eq('https://example.invalid/approval/1')

    expect(Quotes::Counter).not_to receive(:call)
    expect_no_cache_deletion
    quote.accept!(approval_uri: 'https://example.invalid/approval/2')

    expect(committed_quote).to have_attributes(state: 1, approval_uri: 'https://example.invalid/approval/2')
    expect(remote.reload.quotes_count).to eq(1)
  end

  def committed_quote
    Qsql.direct_source.with(connection_owner: ApplicationRecord) { |db| Quotes::Queries::FindQuote.call(db, id: quote.id) }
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
