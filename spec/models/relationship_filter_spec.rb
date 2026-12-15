# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RelationshipFilter do
  let(:account) { Fabricate(:account) }

  describe '#page' do
    let(:account_of_7_months) { Fabricate(:account_stat, statuses_count: 1, last_status_at: 7.months.ago).account }
    let(:account_of_1_day)    { Fabricate(:account_stat, statuses_count: 1, last_status_at: 1.day.ago).account }
    let(:account_of_3_days)   { Fabricate(:account_stat, statuses_count: 1, last_status_at: 3.days.ago).account }
    let(:silent_account)      { Fabricate(:account_stat, statuses_count: 0, last_status_at: nil).account }

    before do
      account.follow!(account_of_7_months)
      account.follow!(account_of_1_day)
      account.follow!(account_of_3_days)
      account.follow!(silent_account)
    end

    it 'counts only mutual follows owned by this account, without losing page order', :aggregate_failures do
      account_of_7_months.follow!(account)
      account_of_3_days.follow!(account)
      other = Fabricate(:account)
      other.follow!(account)
      filter = described_class.new(account, relationship: 'mutual')

      expect(filter.page(1, limit: 1)).to eq([account_of_3_days])
      expect(filter.page(2, limit: 1)).to eq([account_of_7_months])
      expect(filter.page(2, limit: 1).total_count).to eq(2)
    end

    context 'when ordering by last activity' do
      context 'when not filtering' do
        subject do
          described_class.new(account, 'order' => 'active').page(1, limit: 40)
        end

        it 'returns followings ordered by last activity' do
          expect(subject).to eq [account_of_1_day, account_of_3_days, account_of_7_months, silent_account]
        end
      end

      context 'when filtering for dormant accounts' do
        subject do
          described_class.new(account, 'order' => 'active', 'activity' => 'dormant').page(1, limit: 40)
        end

        it 'returns dormant followings ordered by last activity' do
          expect(subject).to eq [account_of_7_months, silent_account]
        end
      end
    end

    context 'when ordering by account creation' do
      context 'when not filtering' do
        subject do
          described_class.new(account, 'order' => 'recent').page(1, limit: 40)
        end

        it 'returns followings ordered by last account creation' do
          expect(subject).to eq [silent_account, account_of_3_days, account_of_1_day, account_of_7_months]
        end
      end

      context 'when filtering for dormant accounts' do
        subject do
          described_class.new(account, 'order' => 'recent', 'activity' => 'dormant').page(1, limit: 40)
        end

        it 'returns dormant followings ordered by last activity' do
          expect(subject).to eq [silent_account, account_of_7_months]
        end
      end
    end
  end
end
