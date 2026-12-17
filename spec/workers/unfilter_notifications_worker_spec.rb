# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UnfilterNotificationsWorker do
  include NotificationFixtureHelpers

  let(:recipient) { Fabricate(:account) }
  let(:sender) { Fabricate(:account) }
  let(:worker) { described_class.new }
  let(:private_message) { Fabricate(:status, account: sender, visibility: :direct) }

  before do
    # Populate multiple kinds of filtered notifications
    mention = Fabricate(:mention, account: recipient, status: private_message)
    Fabricate(:notification, filtered: true, from_account: sender, account: recipient, type: :mention, activity: mention)
    follow_request = sender.request_follow!(recipient)
    Fabricate(:notification, filtered: true, from_account: sender, account: recipient, type: :follow_request, activity: follow_request)
    allow(redis).to receive(:publish)
    allow(redis).to receive(:exists?).and_return(false)
  end

  def conversation_status_ids
    AccountConversation.owned_page(recipient, limit: 3).map(&:last_status_id)
  end

  shared_examples 'shared behavior' do
    context 'when this is the last pending merge job and the user is subscribed to streaming' do
      before do
        redis.set("notification_unfilter_jobs:#{recipient.id}", 1)
        allow(redis).to receive(:exists?).with("subscribed:timeline:#{recipient.id}").and_return(true)
      end

      it 'unfilters notifications, adds private messages to conversations, and pushes to redis' do
        expect { subject }
          .to change { stored_notifications(recipient).select { |notification| notification.from_account_id == sender.id }.map(&:filtered) }.from([true, true]).to([false, false])
          .and change { conversation_status_ids.include?(private_message.id) }.to(true)
          .and change { redis.get("notification_unfilter_jobs:#{recipient.id}").to_i }.by(-1)

        expect(redis).to have_received(:publish).with("timeline:#{recipient.id}:notifications", '{"event":"notifications_merged","payload":"1"}')
      end
    end

    context 'when this is not last pending merge job and the user is subscribed to streaming' do
      before do
        redis.set("notification_unfilter_jobs:#{recipient.id}", 2)
        allow(redis).to receive(:exists?).with("subscribed:timeline:#{recipient.id}").and_return(true)
      end

      it 'unfilters notifications, adds private messages to conversations, and does not push to redis' do
        expect { subject }
          .to change { stored_notifications(recipient).select { |notification| notification.from_account_id == sender.id }.map(&:filtered) }.from([true, true]).to([false, false])
          .and change { conversation_status_ids.include?(private_message.id) }.to(true)
          .and change { redis.get("notification_unfilter_jobs:#{recipient.id}").to_i }.by(-1)

        expect(redis).to_not have_received(:publish).with("timeline:#{recipient.id}:notifications", '{"event":"notifications_merged","payload":"1"}')
      end
    end

    context 'when this is the last pending merge job and the user is not subscribed to streaming' do
      before do
        redis.set("notification_unfilter_jobs:#{recipient.id}", 1)
      end

      it 'unfilters notifications, adds private messages to conversations, and does not push to redis' do
        expect { subject }
          .to change { stored_notifications(recipient).select { |notification| notification.from_account_id == sender.id }.map(&:filtered) }.from([true, true]).to([false, false])
          .and change { conversation_status_ids.include?(private_message.id) }.to(true)
          .and change { redis.get("notification_unfilter_jobs:#{recipient.id}").to_i }.by(-1)

        expect(redis).to_not have_received(:publish).with("timeline:#{recipient.id}:notifications", '{"event":"notifications_merged","payload":"1"}')
      end
    end
  end

  describe '#perform' do
    context 'with recipient and sender' do
      subject { worker.perform(recipient.id, sender.id) }

      it_behaves_like 'shared behavior'

      it 'merges direct mentions by account ID without loading either account' do
        expect(Account).not_to receive(:instantiate)

        subject

        expect(conversation_status_ids).to include(private_message.id)
      end

      it 'merges newest notification first across batches before pushing the merged event', :aggregate_failures do
        stub_const('UnfilterNotificationsWorker::BATCH_SIZE', 1)
        initial = private_message
        later_status = Fabricate(:status, account: sender, visibility: :direct)
        later_mention = Fabricate(:mention, account: recipient, status: later_status)
        later_notification = Fabricate(:notification, filtered: true, account: recipient, type: :mention, activity: later_mention)

        # A public mention must be unfiltered but not added to conversations.
        public_status = Fabricate(:status, account: sender)
        public_mention = Fabricate(:mention, account: recipient, status: public_status)
        public_notification = Fabricate(:notification, filtered: true, account: recipient, type: :mention, activity: public_mention)
        foreign_notification = Fabricate(:notification, filtered: true, type: :status, activity: later_status)
        redis.set("notification_unfilter_jobs:#{recipient.id}", 1)
        allow(redis).to receive(:exists?).with("subscribed:timeline:direct:#{recipient.id}").and_return(true)
        allow(redis).to receive(:exists?).with("subscribed:timeline:#{recipient.id}:notifications").and_return(true)

        subject

        queued = PushConversationWorker.jobs.pluck('args').flatten.map { |id| AccountConversation.find_owned!(recipient.id, id).last_status_id }
        expect(queued).to eq([later_status.id, initial.id])
        expect(conversation_status_ids).to match_array([later_status.id, initial.id])
        expect(Notifications.find(later_notification.id)).not_to be_filtered
        expect(Notifications.find(public_notification.id)).not_to be_filtered
        expect(Notifications.find(foreign_notification.id)).to be_filtered
        expect(redis.get("notification_unfilter_jobs:#{recipient.id}")).to eq('0')
        expect(redis).to have_received(:publish).with("timeline:#{recipient.id}:notifications", '{"event":"notifications_merged","payload":"1"}').once
      end
    end

    context 'with missing records' do
      it 'runs without error for missing sender' do
        expect { worker.perform(recipient.id, nil) }
          .to_not raise_error
      end

      it 'does not mark a merge complete when the queued sender is missing' do
        redis.set("notification_unfilter_jobs:#{recipient.id}", 1)
        missing_sender_id = (2**63) - 1

        expect { worker.perform(recipient.id, missing_sender_id) }
          .not_to change { redis.get("notification_unfilter_jobs:#{recipient.id}") }
        expect(stored_notifications(recipient).map(&:filtered)).to all(be(true))
      end

      it 'runs without error for missing recipient' do
        expect { worker.perform(nil, sender.id) }
          .to_not raise_error
      end
    end
  end
end
