# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Creation, '.save_pending!', :clean_committed_records, use_transactional_tests: false do
  let(:account) { Fabricate(:account) }
  let(:target) { Fabricate(:status, visibility: :public) }
  let(:draft) { Status.new(account:, text: '  A local quote  ', visibility: :public) }
  let(:limiter) { RateLimiter.new(account, family: :statuses) }
  let(:remaining) { limiter.to_headers.fetch('X-RateLimit-Remaining').to_i }

  before do
    draft
    target
  end

  it 'commits the pending quote and its linked conversation before the webhook, account counter, and URI', :aggregate_failures do
    initial_remaining = remaining
    expect(StatusGraphQueries::InsertConversation).to receive(:call).once.ordered.and_call_original
    expect(Posting::Queries::InsertStatus).to receive(:call).once.ordered.and_call_original
    expect(StatusGraphQueries::SetConversationRoot).to receive(:call).once.ordered.and_call_original
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.ordered.and_wrap_original do |insert, db, **binds|
      expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining - 1)
      insert.call(db, **binds)
    end
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', anything).once.ordered.and_wrap_original do |enqueue, *args|
      id = args.last
      Qsql.direct_source.with(connection_owner: ApplicationRecord) do |db|
        status = StatusGraphQueries::FindStatus.call(db, id:)
        quote = Quotes::Queries::QuoteForStatus.call(db, status_id: id)
        root = StatusGraphQueries::FindConversation.call(db, id: status.conversation_id)
        expect(quote).to have_attributes(state: 0, status_id: id, quoted_status_id: target.id)
        expect(root).to have_attributes(parent_status_id: id, parent_account_id: account.id)
        expect(status.uri).to be_nil
      end
      expect(account.reload.statuses_count).to eq(0)
      enqueue.call(*args)
    end
    expect(AccountStatQueries::UpsertStatusesCount).to receive(:call).once.ordered.and_call_original
    expect(Posting::Queries::StoreUri).to receive(:call).once.ordered.and_call_original
    expect(ActivityTracker).to receive(:increment).with('activity:statuses:local').once.ordered.and_call_original

    quote = described_class.save_pending!(draft, target, rate_limit: true)

    expect(quote).to be_persisted.and be_pending
    expect(quote.status).to equal(draft)
    expect(quote.quoted_status).to equal(target)
    expect(quote.account).to equal(account)
    expect(draft.quote).to equal(quote)
    expect(draft.conversation.parent_status).to equal(draft)
    expect(draft.conversation.parent_account).to eq(account)
    expect(draft).to have_attributes(text: 'A local quote', uri: be_present, changes: be_empty)
    expect(account.reload.statuses_count).to eq(1)
  end

  it 'rejects an invalid status without a conversation, pending quote, recorded rate, or webhook', :aggregate_failures do
    draft.text = 'a' * (StatusLengthValidator::MAX_CHARS + 1)
    expect(Posting::Queries::InsertStatus).not_to receive(:call)
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    initial_remaining = remaining

    expect do
      expect { described_class.save_pending!(draft, target, rate_limit: true) }.to raise_error(Mastodon::Persistence::RecordInvalid) do |error|
        expect(error.record).to equal(draft)
        expect(draft.errors[:text]).to include(I18n.t('statuses.over_character_limit', max: StatusLengthValidator::MAX_CHARS))
      end
    end.to not_change(Status, :count).and not_change(Conversation, :count).and not_change(Quote, :count)

    expect(draft).to be_new_record
    expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining)
  end

  it 'rolls back the entire pending transaction and recorded rate if the quote insert result is lost before commit', :aggregate_failures do
    initial_remaining = remaining
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      expect(db.pg.transaction_status).to eq(PG::PQTRANS_INTRANS)
      insert.call(db, **binds)
      expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining - 1)
      raise IOError, 'quote insert result unavailable before commit'
    end

    expect do
      expect { described_class.save_pending!(draft, target, rate_limit: true) }.to raise_error(IOError, 'quote insert result unavailable before commit')
    end.to not_change(Status, :count).and not_change(Conversation, :count).and not_change(Quote, :count)

    expect(draft).to be_new_record
    expect(draft.id).to be_nil
    expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining)
  end

  it 'does not replay the pending write or reverse its rate when COMMIT is acknowledged only by PostgreSQL', :aggregate_failures do
    initial_remaining = remaining
    pending_status_id = nil
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(AccountStatQueries::UpsertStatusesCount).not_to receive(:call)
    expect(Posting::Queries::StoreUri).not_to receive(:call)
    expect(Quotes::Queries::InsertQuote).to receive(:call).once.and_wrap_original do |insert, db, **binds|
      insert.call(db, **binds).tap { pending_status_id = binds.fetch(:status_id) }
    end
    allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
      commit.call
      raise ActiveRecord::ConnectionFailed, 'lost pending quote COMMIT acknowledgement' if pending_status_id
    end

    expect { described_class.save_pending!(draft, target, rate_limit: true) }.to raise_error(ActiveRecord::ConnectionFailed, 'lost pending quote COMMIT acknowledgement')

    expect(Quote.find_by!(status_id: pending_status_id)).to be_pending
    committed = Status.find(pending_status_id)
    expect(committed.conversation.parent_status_id).to eq(committed.id)
    expect(committed.uri).to be_nil
    expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining - 1)
  end

  it 'keeps the pending rows and recorded rate if enqueueing the committed create webhook fails', :aggregate_failures do
    initial_remaining = remaining
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', anything).once.and_raise(IOError, 'webhook enqueue failed')
    expect(AccountStatQueries::UpsertStatusesCount).not_to receive(:call)
    expect(Posting::Queries::StoreUri).not_to receive(:call)

    expect { described_class.save_pending!(draft, target, rate_limit: true) }.to raise_error(IOError, 'webhook enqueue failed')

    expect(Quote.find_by!(status_id: draft.id)).to be_pending
    expect(Status.find(draft.id).uri).to be_nil
    expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining - 1)
  end

  it 'uses the caller transaction for the pending graph without dispatching an uncommitted webhook', :aggregate_failures do
    initial_remaining = remaining
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect(AccountStatQueries::UpsertStatusesCount).not_to receive(:call)
    expect(Posting::Queries::StoreUri).not_to receive(:call)

    expect do
      ApplicationRecord.transaction do
        quote = described_class.save_pending!(draft, target, rate_limit: true)
        expect(Quote.find(quote.id)).to be_pending
        expect(draft.uri).to be_nil
        Qsql.direct_source.with(connection_owner: ApplicationRecord) do |db|
          expect(StatusGraphQueries::FindStatus.call(db, id: draft.id)).to be_nil
        end
        raise Mastodon::Persistence::Rollback
      end
    end.to not_change(Status, :count).and not_change(Conversation, :count).and not_change(Quote, :count)

    expect(limiter.to_headers['X-RateLimit-Remaining'].to_i).to eq(initial_remaining)
  end
end
