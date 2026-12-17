# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountMigration do
  describe 'Normalizations' do
    describe 'acct' do
      it { is_expected.to normalize(:acct).from('  @username@domain  ').to('username@domain') }
    end

    describe 'current_username' do
      it { is_expected.to normalize(:current_username).from('  @username  ').to('username') }
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :account_migration, account: source_account }

    let(:source_account) { Fabricate(:account) }
    let(:target_acct)    { target_account.acct }

    context 'with valid properties' do
      let(:target_account) { Fabricate(:account, username: 'target', domain: 'remote.org') }

      before do
        AccountAliases::Form.new(account: target_account, acct: source_account.acct).save!

        service_double = instance_double(ResolveAccountService)
        allow(ResolveAccountService).to receive(:new).and_return(service_double)
        allow(service_double).to receive(:call).with(target_acct, anything).and_return(target_account)
      end

      it { is_expected.to allow_value(target_account.acct).for(:acct) }
    end

    context 'with unresolvable account' do
      let(:target_acct) { 'target@remote' }

      before do
        service_double = instance_double(ResolveAccountService)
        allow(ResolveAccountService).to receive(:new).and_return(service_double)
        allow(service_double).to receive(:call).with(target_acct, anything).and_return(nil)
      end

      it { is_expected.to_not allow_value(target_acct).for(:acct) }
    end

    context 'with a space in the domain part' do
      let(:target_acct) { 'target@remote. org' }

      it { is_expected.to_not allow_value(target_acct).for(:acct) }
    end
  end

  describe '#remaining_cooldown_days' do
    subject { account_migration.remaining_cooldown_days }

    before { stub_const('AccountMigration::COOLDOWN_PERIOD', 30.days) }

    let(:account_migration) { Fabricate :account_migration, created_at: }

    context 'with a record still in cooldown' do
      let(:created_at) { 15.days.ago }

      it { is_expected.to eq(15) }
    end

    context 'with a record out of cooldown' do
      let(:created_at) { 150.days.ago }

      it { is_expected.to be_negative }
    end
  end

  describe 'migration history and cooldown reads' do
    it 'returns only the owner’s history in reverse ID order and keeps the last move on cooldown' do
      account = Fabricate(:account)
      previous = Fabricate(:account_migration, account: account, created_at: 60.days.ago)
      recent = Fabricate(:account_migration, account: account, created_at: 1.day.ago)
      Fabricate(:account_migration, created_at: 1.day.ago)

      history = described_class.history_for_account(account.id)
      expect(history.map(&:id)).to eq([recent.id, previous.id])
      expect(history.first.target_account).to eq(recent.target_account)
      expect(described_class.latest_for_account(account.id)).to eq(recent)
      expect(described_class.cooldown_for_account(account.id)).to eq(recent)
    end

    it 'keeps history but does not distribute a Move when the destination is deleted' do
      migration = Fabricate(:account_migration)
      Account.by_ids(migration.target_account_id).each(&:delete)

      history = described_class.history_for_account(migration.account_id)
      expect(history.sole).to have_attributes(acct: migration.acct, target_account: nil)
      expect(described_class.delivery_record(migration.id)).to be_nil
    end
  end
end
