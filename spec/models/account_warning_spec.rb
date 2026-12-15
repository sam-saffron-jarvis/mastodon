# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountWarning do
  describe 'Normalizations' do
    describe 'text' do
      it { is_expected.to normalize(:text).from(nil).to('') }
    end
  end

  describe '#appeal_eligible?' do
    context 'when created too long ago' do
      subject { Fabricate.build :account_warning, created_at: (described_class::APPEAL_WINDOW * 2).ago }

      it { is_expected.to_not be_appeal_eligible }
    end

    context 'when created recently' do
      subject { Fabricate.build :account_warning, created_at: (described_class::APPEAL_WINDOW - 2.days).ago }

      it { is_expected.to be_appeal_eligible }
    end
  end

  describe '.for_account_review' do
    it 'returns newest strikes first, with the pending appeal and optional filters applied' do
      account = Fabricate(:account)
      older = Fabricate(:account_warning, target_account: account, text: 'Old', created_at: 4.months.ago)
      recent = Fabricate(:account_warning, target_account: account, text: 'Recent')
      appeal = Fabricate(:appeal, strike: recent, account: account)
      newest = Fabricate(:account_warning, target_account: account, text: '')
      Fabricate(:account_warning)

      expect(described_class.for_account_review(account)).to eq [newest, recent, older]
      records = described_class.for_account_review(account, recent: true, custom: true)
      expect(records).to eq [recent]
      expect(records.first.appeal).to eq appeal
    end
  end

  describe '.find_for_target!' do
    it 'does not load a strike belonging to another recipient' do
      warning = Fabricate(:account_warning)
      other_account = Fabricate(:account)

      expect(described_class.find_for_target!(warning.id, warning.target_account_id)).to eq warning
      expect { described_class.find_for_target!(warning.id, other_account.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
    end
  end

  it 'counts only strikes that still stand for the account' do
    account = Fabricate(:account)
    Fabricate(:account_warning, target_account: account)
    Fabricate(:account_warning, target_account: account, overruled_at: 1.day.ago)
    Fabricate(:account_warning)

    expect(account.previous_strikes_count).to eq 1
  end
end
