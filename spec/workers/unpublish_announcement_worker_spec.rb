# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UnpublishAnnouncementWorker do
  let(:worker) { described_class.new }

  describe 'perform' do
    it 'publishes in user order to recently signed-in subscribers without hydrating recipients', :aggregate_failures do
      freeze_time do
        cutoff = User::Activity::ACTIVE_DURATION.ago
        first = Fabricate(:user, current_sign_in_at: cutoff, confirmed_at: nil)
        inactive = Fabricate(:user, current_sign_in_at: cutoff - 1.second)
        unsubscribed = Fabricate(:user, current_sign_in_at: Time.current)
        last = Fabricate(:user, current_sign_in_at: Time.current, disabled: true)
        delivered = []
        stub_const('Announcements::Broadcast::BATCH_SIZE', 2)
        allow(redis).to receive(:exists?).with(/\Asubscribed:timeline:/) { |key| key != "subscribed:timeline:#{unsubscribed.account_id}" }
        allow(redis).to receive(:publish) { |channel, payload| delivered << [channel, JSON.parse(payload)] }
        expect(User).not_to receive(:instantiate)
        expect(Account).not_to receive(:instantiate)

        events = capture_notifications('sql.qsql') { worker.perform(42) }

        expect(events.map { |event| event.payload[:label] }).to eq(['Announcements::Queries::BroadcastAccounts'] * 2)
        expect(delivered.map(&:first)).to eq(["timeline:#{first.account_id}", "timeline:#{last.account_id}"])
        expect(delivered.map(&:last)).to all(eq('event' => 'announcement.delete', 'payload' => '42'))
        expect(redis).not_to have_received(:exists?).with("subscribed:timeline:#{inactive.account_id}")
      end
    end

    it 'runs without error for missing record' do
      expect { worker.perform(nil) }.to_not raise_error
    end
  end
end
