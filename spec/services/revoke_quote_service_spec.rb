# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RevokeQuoteService do
  subject { described_class.new }

  let!(:alice) { Fabricate(:account) }
  let!(:hank) { Fabricate(:account, username: 'hank', protocol: :activitypub, domain: 'example.com', inbox_url: 'http://example.com/inbox') }

  let(:status) { Fabricate(:status, account: alice) }

  let(:quote) { Fabricate(:quote, quoted_status: status, state: :accepted) }

  before do
    hank.follow!(alice)
  end

  context 'with an accepted quote' do
    it 'revokes the quote and sends a Delete activity' do
      expect { described_class.new.call(quote) }
        .to change { quote.reload.state }.from('accepted').to('revoked')
        .and enqueue_sidekiq_job(ActivityPub::DeliveryWorker).with(
          match_json_values(
            type: 'Delete',
            id: %r{https://.*},
            object: include(
              type: 'QuoteAuthorization',
              id: %r{https://.*},
              attributedTo: ActivityPub::TagManager.instance.uri_for(alice),
              interactionTarget: ActivityPub::TagManager.instance.uri_for(status),
              interactingObject: ActivityPub::TagManager.instance.uri_for(quote.status)
            ),
            actor: ActivityPub::TagManager.instance.uri_for(alice)
          ),
          alice.id,
          hank.inbox_url
        )
    end
  end

  context 'with committed records', :clean_committed_records, use_transactional_tests: false do
    it 'waits for the revocation and counter to commit before queuing its effects', :aggregate_failures do
      quote
      expect(DistributionWorker).to receive(:perform_async).with(quote.status_id, { 'update' => true }).once.ordered.and_wrap_original do |enqueue, *args|
        expect(committed_quote.state).to eq(3)
        expect(Status.find(status.id).quotes_count).to eq(0)
        enqueue.call(*args)
      end
      expect(ActivityPub::DeliveryWorker).to receive(:push_bulk).with([hank.inbox_url], limit: 1_000).once.ordered.and_call_original

      ApplicationRecord.transaction do
        subject.call(quote)
        expect(Quote.find(quote.id)).to be_revoked
        expect(committed_quote.state).to eq(1)
        expect(status.quotes_count).to eq(1)
        expect(DistributionWorker.jobs).to be_empty
        expect(ActivityPub::DeliveryWorker.jobs).to be_empty
      end

      expect(DistributionWorker).to have_enqueued_sidekiq_job(quote.status_id, { 'update' => true })
      expect(ActivityPub::DeliveryWorker).to have_enqueued_sidekiq_job(anything, alice.id, hank.inbox_url)
    end

    it 'does not distribute or decrement when an enclosing transaction rolls back', :aggregate_failures do
      quote
      expect(DistributionWorker).not_to receive(:perform_async)
      expect(ActivityPub::DeliveryWorker).not_to receive(:push_bulk)

      ApplicationRecord.transaction do
        subject.call(quote)
        expect(Quote.find(quote.id)).to be_revoked
        raise ActiveRecord::Rollback
      end

      expect(committed_quote.state).to eq(1)
      expect(status.reload.quotes_count).to eq(1)
    end

    it 'does not replay revocation or send jobs when COMMIT acknowledgement is lost', :aggregate_failures do
      quote
      expect(StatusGraphQueries::UpdateQuote).to receive(:call).once.and_call_original
      expect(DistributionWorker).not_to receive(:perform_async)
      expect(ActivityPub::DeliveryWorker).not_to receive(:push_bulk)
      allow(ApplicationRecord.lease_connection).to receive(:commit_db_transaction).and_wrap_original do |commit|
        commit.call
        raise ActiveRecord::ConnectionFailed, 'lost revoke COMMIT acknowledgement'
      end

      expect { subject.call(quote) }.to raise_error(ActiveRecord::ConnectionFailed, /lost revoke COMMIT acknowledgement/)
      expect(committed_quote.state).to eq(3)
      expect(status.reload.quotes_count).to eq(1)
    end

    it 'skips a Delete activity for a discarded interaction target but still distributes the update', :aggregate_failures do
      quote
      status.discard!
      quote.reload
      expect(ActivityPub::DeliveryWorker).not_to receive(:push_bulk)

      expect { subject.call(quote) }.to enqueue_sidekiq_job(DistributionWorker).with(quote.status_id, { 'update' => true })
      expect(quote.reload).to be_revoked
    end

    def committed_quote
      Qsql.direct_source.with(connection_owner: ApplicationRecord) { |db| StatusGraphQueries::FindQuote.call(db, id: quote.id) }
    end
  end
end
