# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Status::SafeReblogInsert, :clean_committed_records, use_transactional_tests: false do
  subject(:boost) { Fabricate(:account).statuses.create!(reblog: target, text: '', visibility: :public) }

  let(:target) { Fabricate(:status) }
  let(:statement) { NativeReblogWriteQueries::DiscardBoost.variant(:updated_at) }
  let(:stored_boost) { Status.unscoped.where(id: boost.id) }

  before do
    boost
    Status.with_connection(prevent_permanent_checkout: true) do
      Qsql.source.with(connection_owner: Status) { |db| statement.compile!(db) }
    end
    allow(statement).to receive(:call).and_call_original
    allow(TriggerWebhookWorker).to receive(:perform_async)
  end

  it 'uses the Rails save lease and keeps discard callbacks, timestamps, dirty tracking and the update webhook', :aggregate_failures do
    discarded_states = []
    observed_boost = boost
    callback = ->(status) { discarded_states << status.discarded? if status.equal?(observed_boost) }
    Status.set_callback(:discard, :before, callback)
    Status.set_callback(:discard, :after, callback)
    allow(statement).to receive(:call).and_wrap_original do |execute, db, **binds|
      connection = Status.connection_pool.active_connection
      expect(db.pg).to equal(connection.instance_variable_get(:@raw_connection))
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      expect(db.prepare?).to be(false)
      execute.call(db, **binds)
    end

    now = (boost.updated_at + 10.seconds).change(usec: 0)
    travel_to(now) do
      expect { expect(discard_natively).to be(true) }.not_to change { target.reload.reblogs_count }
    end

    expect(discarded_states).to eq([false, true])
    expect(boost.saved_changes.keys).to contain_exactly('deleted_at', 'updated_at')
    expect(boost).not_to have_changes_to_save
    expect(stored_boost.sole).to have_attributes(deleted_at: now, updated_at: now)
    expect(statement).to have_received(:call).once
    expect(TriggerWebhookWorker).to have_received(:perform_async).with('status.updated', 'Status', boost.id).once
  ensure
    Status.skip_callback(:discard, :before, callback)
    Status.skip_callback(:discard, :after, callback)
  end

  it 'touches only deleted_at when stock timestamps have not changed' do
    unchanged = NativeReblogWriteQueries::DiscardBoost.variant
    Status.with_connection(prevent_permanent_checkout: true) do
      Qsql.source.with(connection_owner: Status) { |db| unchanged.compile!(db) }
    end
    expect(unchanged).to receive(:call).with(anything, id: boost.id, deleted_at: boost.updated_at.getutc.floor(6)).once.and_call_original

    travel_to(boost.updated_at, with_usec: true) { expect(discard_natively).to be(true) }

    expect(boost.saved_changes.keys).to eq(['deleted_at'])
    expect(TriggerWebhookWorker).to have_received(:perform_async).with('status.updated', 'Status', boost.id).once
  end

  it 'still reports a successful discard of a deleted row without an update webhook' do
    stored_boost.delete_all

    expect(discard_natively).to be(true)
    expect(boost).to be_discarded
    expect(statement).to have_received(:call).once
    expect(TriggerWebhookWorker).not_to have_received(:perform_async)
  end

  it 'updates a concurrently discarded row as the stock primary-key update does' do
    earlier = 1.day.ago.change(usec: 0)
    stored_boost.update_all(deleted_at: earlier)

    expect(discard_natively).to be(true)
    expect(stored_boost.sole.deleted_at).to be > earlier
    expect(statement).to have_received(:call).once
    expect(TriggerWebhookWorker).to have_received(:perform_async).with('status.updated', 'Status', boost.id).once
  end

  it 'saves additional changes made by discard callbacks through the stock update' do
    observed_boost = boost
    callback = ->(status) { status.text = 'also changed' if status.equal?(observed_boost) }
    Status.set_callback(:discard, :before, callback)

    expect(discard_natively).to be(true)
    expect(stored_boost.sole).to have_attributes(text: 'also changed', discarded?: true)
    expect(statement).not_to have_received(:call)
  ensure
    Status.skip_callback(:discard, :before, callback)
  end

  it 'leaves a scoped update and its zero-row semantics to Rails' do
    Status.unscoped.where(id: 0).scoping(all_queries: true) do
      expect(discard_natively).to be(true)
    end

    expect(stored_boost.sole).not_to be_discarded
    expect(statement).not_to have_received(:call)
    expect(TriggerWebhookWorker).not_to have_received(:perform_async)
  end

  it 'does not replay a typed update that raises' do
    allow(statement).to receive(:call).and_wrap_original do |execute, db, **binds|
      execute.call(db, **binds)
      raise ActiveRecord::StatementInvalid, 'write failed'
    end

    expect { discard_natively }.to raise_error(ActiveRecord::StatementInvalid, 'write failed')
    expect(stored_boost.sole).not_to be_discarded
    expect(statement).to have_received(:call).once
    expect(TriggerWebhookWorker).not_to have_received(:perform_async)
  end

  it 'keeps unmarked discards on the stock update' do
    expect(boost.discard).to be(true)
    expect(stored_boost.sole).to be_discarded
    expect(statement).not_to have_received(:call)
  end

  def discard_natively
    boost.native_reblog_discard = true
    boost.discard
  end
end
