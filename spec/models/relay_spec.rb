# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Relay do
  describe 'Normalizations' do
    describe 'acct' do
      it { is_expected.to normalize(:acct).from('  @foo@bar  ').to('foo@bar') }
    end
  end

  describe 'Validations' do
    subject { described_class.new(account: Fabricate(:account)) }

    it { is_expected.to validate_presence_of(:acct).on(:preflight) }
    it { is_expected.to validate_presence_of(:inbox_url).on(:create) }
    it { is_expected.to validate_presence_of(:uri).on(:create) }
    it { is_expected.to validate_presence_of(:account_id).on(:create) }
    it 'rejects a duplicate URI without changing the existing relay' do
      existing = Fabricate(:relay)
      duplicate = Fabricate.build(:relay, uri: existing.uri)

      expect { duplicate.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(duplicate.errors.added?(:uri, :taken)).to be true
      expect(existing.reload).to be_persisted
    end
  end

  describe 'State and direction' do
    it 'persists accepted broadcast relays without making them bidirectional' do
      relay = Fabricate(:relay, state: :accepted, direction: :broadcast)

      expect(relay.reload).to be_enabled.and be_broadcast
      expect(described_class.forwarding_actor?(relay.account_id)).to be(false)
    end

    it 'rejects unknown states and directions rather than using defaults' do
      relay = Fabricate.build(:relay, state: :invented, direction: :outward)

      expect { relay.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(relay.errors.attribute_names).to include(:state, :direction)
    end
  end

  describe '.delivery_inboxes' do
    it 'includes accepted public and opted-in relays only for the owner of the preference', :aggregate_failures do
      account = Fabricate(:account)
      other_account = Fabricate(:account)
      public_relay = Fabricate(:relay, state: :accepted, direction: :broadcast)
      opted_in = Fabricate(:relay, state: :accepted, requires_opt_in: true)
      opted_out = Fabricate(:relay, state: :accepted, requires_opt_in: true)
      pending = Fabricate(:relay, state: :pending, requires_opt_in: true)
      Fabricate(:relay_preference, account:, relay: opted_in)
      Fabricate(:relay_preference, account:, relay: opted_out, enabled: false)
      Fabricate(:relay_preference, account:, relay: pending)

      expect(described_class.delivery_inboxes(account.id)).to eq([public_relay.inbox_url, opted_in.inbox_url])
      expect(described_class.delivery_inboxes(other_account.id)).to eq([public_relay.inbox_url])
      expect(described_class.find(pending.id)).to be_pending
    end
  end

  describe 'Callbacks' do
    describe 'Ensure disabled on destroy' do
      before { stub_services }

      context 'when relay is enabled' do
        let(:relay) { Fabricate :relay, state: :accepted }

        it 'sends undo when destroying the record' do
          relay.destroy!

          expect(ActivityPub::DeliveryWorker)
            .to have_received(:perform_async).with(match('Undo'), Account.representative.id, relay.inbox_url)
        end
      end

      context 'when relay is not enabled' do
        let(:relay) { Fabricate :relay, state: :pending }

        it 'sends undo when destroying the record' do
          relay.destroy!

          expect(ActivityPub::DeliveryWorker)
            .to_not have_received(:perform_async)
        end
      end
    end
  end

  describe '#to_log_human_identifier' do
    subject { relay.to_log_human_identifier }

    let(:relay) { Fabricate.build :relay }

    it { is_expected.to eq(relay.account.uri) }
  end

  describe '#disable' do
    let(:relay) { Fabricate :relay, state: :accepted, follow_activity_id: 'https://host.example/123' }

    before { stub_services }

    it 'changes state to idle and removes the activity id' do
      expect { relay.disable! }
        .to change { relay.reload.state }.to('idle')
        .and change { relay.reload.follow_activity_id }.to(be_nil)
      expect(ActivityPub::DeliveryWorker)
        .to have_received(:perform_async).with(match_json_values(type: 'Undo'), Account.representative.id, relay.inbox_url)
      expect(DeliveryFailureTracker)
        .to have_received(:reset!).with(relay.inbox_url)
    end
  end

  describe '#enable' do
    let(:relay) { Fabricate :relay, state: :idle, follow_activity_id: '' }

    before { stub_services }

    it 'changes state to pending and populates the activity id' do
      expect { relay.enable! }
        .to change { relay.reload.state }.to('pending')
        .and change { relay.reload.follow_activity_id }.to(be_present)
      expect(ActivityPub::DeliveryWorker)
        .to have_received(:perform_async).with(match_json_values(type: 'Follow'), Account.representative.id, relay.inbox_url)
      expect(DeliveryFailureTracker)
        .to have_received(:reset!).with(relay.inbox_url)
    end
  end

  def stub_services
    allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
    allow(DeliveryFailureTracker).to receive(:reset!)
  end
end
