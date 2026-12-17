# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountModerationNote do
  describe '.about_account' do
    it 'returns only notes about the selected account, oldest first' do
      account = Fabricate(:account)
      note1 = Fabricate(:account_moderation_note, target_account: account)
      Fabricate(:account_moderation_note, account:)
      note2 = Fabricate(:account_moderation_note, target_account: account)

      expect(described_class.about_account(account.id)).to eq([note1, note2])
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :account_moderation_note }

    describe 'content' do
      it { is_expected.to_not allow_value('').for(:content) }
      it { is_expected.to validate_length_of(:content).is_at_most(described_class::CONTENT_SIZE_LIMIT) }
    end
  end

  describe '.for_account_review' do
    it 'loads only notes about the recipient in ascending order with their authors' do
      account = Fabricate(:account)
      first = Fabricate(:account_moderation_note, target_account: account)
      Fabricate(:account_moderation_note)
      last = Fabricate(:account_moderation_note, target_account: account)

      notes = described_class.for_account_review(account.id)

      expect(notes).to eq [first, last]
      expect(notes.map(&:account)).to eq [first.account, last.account]
    end
  end
end
