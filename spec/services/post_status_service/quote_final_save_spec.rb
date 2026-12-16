# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Creation, '.save_final!', :clean_committed_records, use_transactional_tests: false do
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:status) { Status.new(account:, text: 'A quote', visibility: :public) }

  before do
    quote = Quotes::Creation.save_pending!(status, target)
    quote.ensure_quoted_access
    quote.accept!
    allow(TriggerWebhookWorker).to receive(:perform_async).and_call_original
  end

  it 'reads the owned poll exactly once and enqueues the final webhook without rewriting a clean status', :aggregate_failures do
    timestamp = status.updated_at
    expect(StatusGraphQueries::PollForStatus).to receive(:call).once.and_wrap_original do |query, db, **binds|
      query.call(db, **binds).tap { expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS) }
    end
    expect(Posting::Queries::ReviseContent).not_to receive(:call)
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.updated', 'Status', status.id).once.and_wrap_original do |enqueue, *args|
      expect(ApplicationRecord.current_transaction).not_to be_open
      expect(Quote.find_by!(status_id: status.id)).to be_accepted
      enqueue.call(*args)
    end

    described_class.save_final!(status)

    expect(status.poll).to be_nil
    expect(status.changes).to be_empty
    expect(Status.find(status.id).updated_at).to eq(timestamp)
  end

  it 'reads an independently committed poll with its exact types and status inverse', :aggregate_failures do
    id = insert_poll

    described_class.save_final!(status)

    expect(status.poll).to have_attributes(id:, options: ['One, two', 'Three'], cached_tallies: [1, 2], status_id: status.id, changes: be_empty)
    expect(status.poll.status).to equal(status)
    expect(status.poll_id).to be_nil
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', status.id)
  end

  it 'does not resample a previously loaded poll miss after an independent insert', :aggregate_failures do
    expect(status.poll).to be_nil
    id = insert_poll

    events = capture_notifications('sql.qsql') { described_class.save_final!(status) }

    expect(events.map { |event| event.payload[:label] }).not_to include('StatusGraphQueries::PollForStatus')
    expect(status.poll).to be_nil
    expect(Poll.find_by(status_id: status.id).id).to eq(id)
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', status.id)
  end

  it 'preserves the previously loaded poll and inverse if another status instance changes the options', :aggregate_failures do
    id = insert_poll
    poll = status.poll
    expect(poll.options).to eq(['One, two', 'Three'])
    Status.write { |db| StatusFixture::ChangeOptions.call(db, id:, options: %w(Four Five)) }

    described_class.save_final!(status)

    expect(status.poll).to equal(poll)
    expect(status.poll.options).to eq(['One, two', 'Three'])
    expect(status.poll.status).to equal(status)
    expect(Poll.find(id).options).to eq(%w(Four Five))
  end

  it 'preserves an independently changed status when the final save is clean', :aggregate_failures do
    StatusFixture.write_row(Status.find(status.id), text: 'Concurrent edit')

    described_class.save_final!(status)

    expect(Status.find(status.id).text).to eq('Concurrent edit')
    expect(status.text).to eq('A quote')
    expect(TriggerWebhookWorker).to have_enqueued_sidekiq_job('status.updated', 'Status', status.id)
  end

  it 'writes an intentional late edit and only enqueues its webhook after commit', :aggregate_failures do
    status.text = 'Edited before the final save'
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.updated', 'Status', status.id).once.and_wrap_original do |enqueue, *args|
      expect(ApplicationRecord.current_transaction).not_to be_open
      expect(Status.find(status.id).text).to eq('Edited before the final save')
      enqueue.call(*args)
    end

    described_class.save_final!(status)

    expect(status.changes).to be_empty
    expect(status.quote).to be_accepted
  end

  it 'validates even when there are no dirty attributes and leaves the committed quote intact on failure', :aggregate_failures do
    StatusFixture.write_row(status, text: 'a' * (StatusLengthValidator::MAX_CHARS + 1))
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(Posting::Queries::ReviseContent).not_to receive(:call)

    expect { described_class.save_final!(status) }.to raise_error(Mastodon::Persistence::RecordInvalid) do |error|
      expect(error.record).to equal(status)
      expect(error.record.errors[:text]).to be_present
    end

    stored = Status.find(status.id)
    expect(stored.quote).to be_accepted
    expect(stored.mentions.sole).to have_attributes(account_id: target.account_id, silent: true)
  end

  it 'does not retry any phase or dispatch when the final poll read result is lost', :aggregate_failures do
    expect(StatusGraphQueries::PollForStatus).to receive(:call).once.and_wrap_original do |query, db, **binds|
      query.call(db, **binds)
      raise IOError, 'lost poll read result during final quote save'
    end
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)
    expect(Posting::Queries::ReviseContent).not_to receive(:call)
    expect(TriggerWebhookWorker).not_to receive(:perform_async)

    expect { described_class.save_final!(status) }.to raise_error(IOError, 'lost poll read result during final quote save')

    expect(Quote.find_by!(status_id: status.id)).to be_accepted
    expect(status.mentions.sole).to be_silent
  end

  it 'does not replay the final update or enqueue its webhook when COMMIT acknowledgement is lost', :aggregate_failures do
    status.text = 'Text submitted on the final save'
    expect(Quotes::Queries::InsertQuote).not_to receive(:call)
    expect(Posting::Queries::ReviseContent).to receive(:call).once.and_call_original
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost final quote COMMIT acknowledgement'
    end

    expect { described_class.save_final!(status) }.to raise_error(ActiveRecord::ConnectionFailed, 'lost final quote COMMIT acknowledgement')

    expect(Status.find(status.id).text).to eq('Text submitted on the final save')
    expect(Quote.find_by!(status_id: status.id)).to be_accepted
    expect(status.mentions.sole).to be_silent
  end

  it 'uses the caller transaction and does not enqueue an update when it rolls back', :aggregate_failures do
    status.text = 'Should not commit'
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    ApplicationRecord.transaction do
      described_class.save_final!(status)
      expect(Status.find(status.id).text).to eq('Should not commit')
      raise Mastodon::Persistence::Rollback
    end

    expect(Status.find(status.id).text).to eq('A quote')
    expect(Quote.find_by!(status_id: status.id)).to be_accepted
  end

  def insert_poll
    now = Time.current.getutc.floor(6)
    Qsql.direct_source.with(connection_owner: ApplicationRecord, allowed_writes: ['StatusGraphQueries::InsertPoll']) do |db|
      StatusGraphQueries::InsertPoll.call(
        db, account_id: account.id, status_id: status.id, cached_tallies: [1, 2], expires_at: now + 1.hour,
        hide_totals: false, last_fetched_at: nil, lock_version: 0, multiple: false, options: ['One, two', 'Three'],
        voters_count: 3, votes_count: 3, created_at: now, updated_at: now
      ).id
    end
  end
end
