# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AddToPublicStatusesIndexWorker do
  describe '#perform' do
    let(:account) { Fabricate(:account, indexable: indexable) }
    let(:account_id) { account.id }

    before do
      allow(AccountSearch::PublicStatuses).to receive(:import)
    end

    context 'when account is indexable' do
      let(:indexable) { true }

      it 'adds the account to the public statuses index' do
        subject.perform(account_id)
        expect(AccountSearch::PublicStatuses).to have_received(:import).with(account_id)
      end
    end

    context 'when account is not indexable' do
      let(:indexable) { false }

      it 'does not add the account to public statuses index' do
        subject.perform(account_id)
        expect(AccountSearch::PublicStatuses).to_not have_received(:import)
      end
    end

    context 'when account does not exist' do
      let(:account) { nil }
      let(:account_id) { 999 }

      it 'does not raise an error' do
        expect(subject.perform(account_id)).to be true
        expect(AccountSearch::PublicStatuses).not_to have_received(:import)
      end
    end
  end
end
