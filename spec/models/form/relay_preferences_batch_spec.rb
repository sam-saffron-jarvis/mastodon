# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Form::RelayPreferencesBatch do
  let(:batch) { described_class.new }

  describe '#save' do
    subject { batch.save }

    let!(:relay) { Fabricate(:relay, requires_opt_in: true, state: :accepted) }
    let(:relay_ids) { [] }
    let(:current_account) { Fabricate(:account) }

    before do
      batch.assign_attributes(
        current_account:,
        relay_ids:
      )
    end

    it 'does not change an existing preference when the submitted relay is not offered' do
      pending = Fabricate(:relay, requires_opt_in: true, state: :pending)
      opted_in = RelayPreference.create!(account: current_account, relay:, enabled: true)
      batch.relay_ids = [pending.id.to_s]

      expect { subject }.to not_change { RelayPreference.for_account(current_account.id).map(&:id) }
      expect(batch.errors.added?(:relay_ids, :invalid)).to be true
      expect(opted_in.reload).to be_enabled
      expect(current_account).to_not be_blocking(relay.account)
    end

    it 'does not opt out of an unavailable relay that was not rendered in settings' do
      pending = Fabricate(:relay, requires_opt_in: true, state: :pending)
      preference = RelayPreference.create!(account: current_account, relay: pending, enabled: true)

      expect { subject }.to not_change { preference.reload.enabled? }
      expect(current_account).to_not be_blocking(pending.account)
    end

    context 'when user has not been opted-in before' do
      let(:relay_ids) { [relay.id] }

      it 'creates a relay preference' do
        expect { subject }.to change { RelayPreference.for_account_and_relay(current_account.id, relay.id)&.enabled? }.from(nil).to(true)
      end
    end

    context 'when user has been opted-in before' do
      let(:relay_ids) { [] }
      let!(:relay_preference) { RelayPreference.create!(account: current_account, relay:, enabled: true) }

      it 'updates relay preference' do
        expect { subject }.to change { relay_preference.reload.enabled? }.from(true).to(false)
          .and change { current_account.blocking?(relay.account) }.from(false).to(true)
      end

      it 'sends block activity to relay' do
        allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
        subject
        expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(match('Block'), current_account.id, relay.inbox_url)
      end
    end

    context 'when user has opted-out before' do
      let(:relay_ids) { [relay.id] }
      let(:relay_preference) { RelayPreference.create!(account: current_account, relay:, enabled: false) }

      before do
        relay_preference.account.block!(relay.account)
      end

      it 'updates relay preference' do
        expect { subject }.to change { relay_preference.reload.enabled? }.from(false).to(true)
          .and change { current_account.blocking?(relay.account) }.from(true).to(false)
      end

      it 'sends undo block activity to relay' do
        allow(ActivityPub::DeliveryWorker).to receive(:perform_async)
        subject
        expect(ActivityPub::DeliveryWorker).to have_received(:perform_async).with(match('Undo'), current_account.id, relay.inbox_url)
      end
    end
  end
end
