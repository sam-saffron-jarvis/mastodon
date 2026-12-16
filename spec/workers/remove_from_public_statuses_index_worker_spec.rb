# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemoveFromPublicStatusesIndexWorker do
  describe '#perform' do
    let(:account) { Fabricate(:account, indexable: indexable) }
    let(:account_id) { account.id }

    before do
      allow(AccountSearch::PublicStatuses).to receive(:remove)
    end

    context 'when account is not indexable' do
      let(:indexable) { false }

      it 'removes the account from public statuses index' do
        subject.perform(account_id)
        expect(AccountSearch::PublicStatuses).to have_received(:remove).with(account_id)
      end
    end

    context 'when account is indexable' do
      let(:indexable) { true }

      it 'does not remove the account from public statuses index' do
        subject.perform(account_id)
        expect(AccountSearch::PublicStatuses).to_not have_received(:remove)
      end
    end

    context 'when account does not exist' do
      let(:account) { nil }
      let(:account_id) { 999 }

      it 'does not raise an error' do
        expect(subject.perform(account_id)).to be true
        expect(AccountSearch::PublicStatuses).not_to have_received(:remove)
      end
    end
  end
end
