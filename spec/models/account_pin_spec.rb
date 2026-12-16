# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountPin do
  describe 'required participants' do
    %i(account target_account).each do |participant|
      it "rejects a pin without its #{participant}", :aggregate_failures do
        attributes = { account: Fabricate(:account), target_account: Fabricate(:account) }
        pin = described_class.new(attributes.except(participant))
        expect(pin).not_to be_valid
        expect(pin.errors.of_kind?("#{participant}_id", :blank)).to be(true)
        expect { pin.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      end
    end
  end

  describe 'Validations' do
    describe 'the follow relationship' do
      subject { Fabricate.build :account_pin, account: account }

      let(:account) { Fabricate :account }
      let(:target_account) { Fabricate :account }

      context 'when account is following target account' do
        before { account.follow!(target_account) }

        it { is_expected.to allow_value(target_account).for(:target_account).against(:base) }
      end

      context 'when account is not following target account' do
        it { is_expected.to_not allow_value(target_account).for(:target_account).against(:base).with_message(not_following_message) }

        def not_following_message
          I18n.t('accounts.pin_errors.following')
        end
      end
    end
  end

  describe '.visible_endorsement_page' do
    it 'filters unavailable accounts before applying target account ID cursors and loads the serializer associations' do
      owner = Fabricate(:account)
      older = Fabricate(:user).account
      newer = Fabricate(:account)
      suspended = Fabricate(:account, suspended: true)
      deleting = Fabricate(:account, requested_deletion: true)
      # Pin creation order differs from account ID order.
      Fabricate(:account_pin, account: owner, target_account: newer)
      Fabricate(:account_pin, account: owner, target_account: older)
      Fabricate(:account_pin, account: owner, target_account: suspended)
      Fabricate(:account_pin, account: owner, target_account: deleting)

      expect(described_class.visible_endorsement_page(owner.id, limit: 1, max_id: nil, since_id: older.id)).to eq([newer])

      page = described_class.visible_endorsement_page(owner.id, limit: 1, max_id: newer.id, since_id: nil)
      expect(page.map(&:id)).to eq([older.id])
      expect(page.first.preloaded?(:user)).to be(true)
      expect(page.first.preloaded?(:account_stat)).to be(true)
      expect(page.first.user).to eq(older.user)
      expect(page.first.user.encrypted_password).to be_blank
      expect(described_class.visible_endorsements(owner.id)).to eq([older, newer])
    end
  end

  describe 'Account merge' do
    it 'moves non-conflicting pins in both directions without replacing an existing pin' do
      survivor = Fabricate(:account)
      duplicate = Fabricate(:account)
      target = Fabricate(:account)
      outgoing = Fabricate(:account_pin, account: duplicate)
      incoming = Fabricate(:account_pin, target_account: duplicate)
      conflict = Fabricate(:account_pin, account: duplicate, target_account: target)
      existing = Fabricate(:account_pin, account: survivor, target_account: target)

      AccountMerge::Consolidate.reattribute!(from: duplicate, into: survivor)

      expect(outgoing.reload.account_id).to eq(survivor.id)
      expect(incoming.reload.target_account_id).to eq(survivor.id)
      expect(conflict.reload.account_id).to eq(duplicate.id)
      expect(described_class.find_pair(survivor.id, target.id)).to eq(existing)
    end
  end
end
