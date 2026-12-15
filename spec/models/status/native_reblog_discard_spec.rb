# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Reblogs::Undo, :clean_committed_records, use_transactional_tests: false do
  subject(:undo) { described_class.new.call(account, target.id) }

  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status) }
  let!(:boost) { ReblogService.new.call(account, target) }

  it 'sets the discard time and predicts the count without decrementing it before the worker runs', :aggregate_failures do
    now = boost.updated_at.floor + 10.seconds
    travel_to(now) do
      expect(undo).to have_attributes(original: have_attributes(id: target.id), count: 0)
      expect(Status.find_including_discarded!(boost.id)).to have_attributes(deleted_at: now, updated_at: now)
      expect(target.reload.reblogs_count).to eq(1)
      expect(RemovalWorker).to have_enqueued_sidekiq_job(boost.id).once
    end

    RemovalWorker.new.perform(boost.id)
    RemovalWorker.new.perform(boost.id)
    expect(target.reload.reblogs_count).to eq(0)
    expect { Status.find_including_discarded!(boost.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
  end

  it 'runs the local update webhook before the confirmed removal intent', :aggregate_failures do
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.updated', 'Status', boost.id).once.ordered.and_call_original
    expect(RemovalWorker).to receive(:perform_async).with(boost.id).once.ordered.and_call_original

    ApplicationRecord.transaction do
      expect(undo.count).to eq(0)
      expect(Status.find_including_discarded!(boost.id)).to be_discarded
      expect(TriggerWebhookWorker).not_to have_enqueued_sidekiq_job('status.updated', 'Status', boost.id)
      expect(RemovalWorker).not_to have_enqueued_sidekiq_job
    end

    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', boost.id).once
    expect(RemovalWorker).to have_enqueued_sidekiq_job(boost.id).once
  end

  it 'leaves the original and worker untouched when the caller rolls back', :aggregate_failures do
    ApplicationRecord.transaction do
      expect(undo.count).to eq(0)
      expect(Status.find_including_discarded!(boost.id)).to be_discarded
      expect(RemovalWorker).not_to have_enqueued_sidekiq_job
      raise ActiveRecord::Rollback
    end

    expect(Status.find(boost.id)).not_to be_discarded
    expect(target.reload.reblogs_count).to eq(1)
    expect(TriggerWebhookWorker).not_to have_enqueued_sidekiq_job('status.updated', 'Status', boost.id)
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job
  end

  it 'does not rewrite a concurrent discard or enqueue a second removal', :aggregate_failures do
    discarded_at = Time.current.floor(6)
    caller = Thread.current
    allow(StatusGraphQueries::LockStatus).to receive(:call).and_wrap_original do |lock, db, **binds|
      if Thread.current.equal?(caller)
        on_separate_database_connection(ApplicationRecord) do
          Status.write do |other_db|
            StatusGraphQueries::DiscardStatus.variant(:updated_at).call(other_db, id: boost.id, deleted_at: discarded_at, updated_at: discarded_at)
          end
        end
      end
      lock.call(db, **binds)
    end

    expect(undo.count).to eq(1)
    expect(Status.find_including_discarded!(boost.id)).to have_attributes(deleted_at: discarded_at, updated_at: discarded_at)
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job
  end

  it 'propagates a write error and rolls back instead of retrying discard', :aggregate_failures do
    statement = StatusGraphQueries::DiscardStatus.variant(:updated_at)
    expect(statement).to receive(:call).once.and_wrap_original do |write, db, **binds|
      write.call(db, **binds)
      raise ActiveRecord::StatementInvalid, 'boost discard failed'
    end

    expect { undo }.to raise_error(ActiveRecord::StatementInvalid, 'boost discard failed')
    expect(Status.find(boost.id)).not_to be_discarded
    expect(target.reload.reblogs_count).to eq(1)
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job
  end

  it 'does not repeat discard or enqueue a job when COMMIT acknowledgement is lost', :aggregate_failures do
    statement = StatusGraphQueries::DiscardStatus.variant(:updated_at)
    expect(statement).to receive(:call).once.and_call_original
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost unreblog COMMIT reply'
    end

    expect { undo }.to raise_error(ActiveRecord::ConnectionFailed, 'lost unreblog COMMIT reply')
    expect(Status.find_including_discarded!(boost.id)).to be_discarded
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job
    expect(described_class.new.call(account, target.id).count).to eq(1)
    expect(RemovalWorker).not_to have_enqueued_sidekiq_job
  end
end
