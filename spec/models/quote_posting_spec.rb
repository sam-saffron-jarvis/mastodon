# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::Posting, :clean_committed_records, use_transactional_tests: false do
  let(:author) { Fabricate(:account) }
  let(:target) { Fabricate(:status) }
  let(:draft) { Status.new(account: author, text: 'Independent comment', rate_limit: true) }
  let(:pending) { Quote.new(status: draft, quoted_status: target) }

  before { draft.assign_pending_quote(pending) }

  it 'keeps the pending post durable if the first post-commit effect fails' do
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.created', 'Status', kind_of(Integer)).and_raise(IOError, 'offline')
    expect { draft.save_pending_quote! }.to raise_error(IOError, 'offline')
    stored = Status.find(draft.id)
    expect(stored.uri).to be_nil
    expect(stored.conversation.parent_status_id).to eq(stored.id)
    expect(stored.quote).to be_pending
    expect(stored.quote.quoted_status_id).to eq(target.id)
  end

  it 'refreshes an existing unsaved account counter after the pending commit' do
    AccountStat.where(account_id: author.id).delete_all
    snapshot = author.build_account_stat
    expect(snapshot).to be_new_record
    draft.save_pending_quote!
    expect(author.account_stat).to equal(snapshot)
    expect(snapshot).to be_persisted
    expect(snapshot).not_to be_changed
    expect(snapshot.statuses_count).to eq(1)
    expect(snapshot.last_status_at).to be_within(0.000001).of(draft.created_at)
    expect(AccountStat.find(snapshot.id).statuses_count).to eq(1)
  end

  it 'unwinds the rate reservation and restores a draft on outer rollback' do
    limiter = RateLimiter.new(author, family: :statuses)
    remaining = -> { limiter.to_headers.fetch('X-RateLimit-Remaining').to_i }
    before = remaining.call
    expect(TriggerWebhookWorker).not_to receive(:perform_async)
    expect do
      Status.write do
        draft.save_pending_quote!
        expect(remaining.call).to eq(before - 1)
        raise IOError, 'cancel'
      end
    end.to raise_error(IOError, 'cancel')
    expect(remaining.call).to eq(before)
    expect(draft).to be_new_record
    expect(draft.id).to be_nil
    expect(draft.conversation_id).to be_nil
    expect(pending).to be_new_record
    expect(pending.id).to be_nil
    expect(Quote.count).to eq(0)
  end

  it 'preserves concurrent updates on final validation but still sends the update webhook' do
    draft.save_pending_quote!
    expect(draft.quote.quoted_status).to equal(target)
    Status.find(draft.id).update!(text: 'Concurrent edit')
    expect(TriggerWebhookWorker).to receive(:perform_async).with('status.updated', 'Status', draft.id).once
    draft.finalize_quote!
    expect(Status.find(draft.id).text).to eq('Concurrent edit')
  end
end
