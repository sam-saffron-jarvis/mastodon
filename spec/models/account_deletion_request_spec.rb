# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountDeletionRequest do
  describe 'Account ownership' do
    it 'rejects a request without an account' do
      expect { described_class.create! }.to raise_error(Mastodon::Persistence::RecordInvalid)
    end

    it 'loads the account attached to a stored request' do
      account = Fabricate(:account)
      request = Fabricate(:account_deletion_request, account: account)

      expect(described_class.find(request.id).account).to eq(account)
    end
  end

  describe '.delete_for_account' do
    it 'removes only requests for the selected account' do
      request = Fabricate(:account_deletion_request)
      other = Fabricate(:account_deletion_request)

      expect { described_class.delete_for_account(request.account_id) }
        .to change { described_class.for_account(request.account_id) }.from(request).to(nil)
      expect(described_class.for_account(other.account_id)).to eq(other)
    end
  end

  describe '#due_at' do
    before { stub_const 'AccountDeletionRequest::DELAY_TO_DELETION', 1.day }

    it 'returns time from created at with delay added' do
      account_deletion_request = Fabricate :account_deletion_request, created_at: Date.current.at_midnight
      expect(account_deletion_request.due_at)
        .to be_within(0.1).of(Date.tomorrow.at_midnight)
    end
  end
end
