# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PollExpirationNotifyWorker do
  let(:worker) { described_class.new }
  let(:account) { Fabricate(:account, domain: remote? ? 'example.com' : nil) }
  let(:status) { Fabricate(:status, account: account) }
  let(:poll) { Fabricate(:poll, status: status, account: account) }
  let(:remote?) { false }
  let(:poll_vote) { Fabricate(:poll_vote, poll: poll) }

  describe '#perform' do
    it 'runs without error for missing record' do
      expect { worker.perform(nil) }.to_not raise_error
    end

    context 'when poll is not expired' do
      it 'requeues job' do
        worker.perform(poll.id)
        expect(described_class.sidekiq_options_hash['lock']).to be :until_executing
        expect(described_class).to have_enqueued_sidekiq_job(poll.id).at(poll.expires_at + 5.minutes)
      end
    end

    context 'when a local expired poll is loaded for notification' do
      let(:large_id) { 9_007_199_254_740_993 }
      let(:status) { Fabricate(:status, id: large_id, account: account) }

      before do
        poll
        travel_to poll.expires_at + 5.minutes
      end

      it 'enqueues the exact bigint without instantiating the owner Status' do
        instantiated = []
        subscriber = ->(event) { instantiated << event.payload[:class_name] }

        ActiveSupport::Notifications.subscribed(subscriber, 'instantiation.active_record') do
          worker.perform(poll.id)
        end

        expect(ActivityPub::DistributePollUpdateWorker).to have_enqueued_sidekiq_job(large_id)
        expect(instantiated).to_not include('Status')
      end

      it 'reads a fresh Poll and uses its persisted owner on each invocation' do
        worker.perform(poll.id)
        replacement = Fabricate(:status, account: account)
        Status.write { |db| StatusFixture::MovePoll.call(db, id: poll.id, status_id: replacement.id) }

        worker.perform(poll.id)

        expect(ActivityPub::DistributePollUpdateWorker).to have_enqueued_sidekiq_job(large_id)
        expect(ActivityPub::DistributePollUpdateWorker).to have_enqueued_sidekiq_job(replacement.id)
      end

      it 'raises the required-owner error before enqueue for a discarded owner' do
        StatusFixture.write_row(status, deleted_at: Time.current)

        expect { worker.perform(poll.id) }.to raise_error(NoMethodError) { |error|
          expect(error.name).to eq(:id)
          expect(error.receiver).to be_nil
          expect(error.original_message).to eq("undefined method 'id' for nil")
        }
        expect(ActivityPub::DistributePollUpdateWorker.jobs).to be_empty
        expect(LocalNotificationWorker.jobs).to be_empty
      end
    end

    context 'when poll is expired' do
      before do
        poll_vote

        travel_to poll.expires_at + 5.minutes

        worker.perform(poll.id)
      end

      context 'when poll is local' do
        it 'notifies voters, owner, and local voters' do
          expect(ActivityPub::DistributePollUpdateWorker).to have_enqueued_sidekiq_job(poll.status.id)

          expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(poll.account.id, poll.id, 'Poll', 'poll')

          expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(poll_vote.account.id, poll.id, 'Poll', 'poll')
        end
      end

      context 'when poll is remote' do
        let(:remote?) { true }

        it 'does not notify remote voters or owner, does notify local voters' do
          expect(ActivityPub::DistributePollUpdateWorker).to_not have_enqueued_sidekiq_job(poll.status.id)

          expect(LocalNotificationWorker).to_not have_enqueued_sidekiq_job(poll.account.id, poll.id, 'Poll', 'poll')

          expect(LocalNotificationWorker).to have_enqueued_sidekiq_job(poll_vote.account.id, poll.id, 'Poll', 'poll')
        end
      end
    end
  end
end
