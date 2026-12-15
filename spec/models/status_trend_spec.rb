# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusTrend do
  it_behaves_like 'RankedTrend'

  describe 'persisted associations' do
    it 'requires a status' do
      trend = Fabricate.build(:status_trend, status: nil)

      expect(trend.save).to be(false)
      expect(trend.errors.of_kind?(:status, :blank)).to be(true)
      expect(trend).to be_new_record
    end

    it 'requires a account' do
      trend = Fabricate.build(:status_trend, account: nil)

      expect(trend.save).to be(false)
      expect(trend.errors.of_kind?(:account, :blank)).to be(true)
      expect(trend).to be_new_record
    end

    it 'loads the associated records from storage' do
      trend = Fabricate(:status_trend)
      persisted = described_class.find(trend.id)

      expect(persisted.status).to eq(trend.status)
      expect(persisted.account).to eq(trend.account)
    end
  end

  describe 'Scopes' do
    describe '.allowed' do
      context 'with multiple trends per account' do
        let(:account) { Fabricate :account }
        let!(:allowed_high_score) { Fabricate :status_trend, allowed: true, score: 10, account: }

        before do
          Fabricate :status_trend, allowed: false, score: 25
          Fabricate :status_trend, allowed: true, score: 2, account:
        end

        it 'returns allowed records with account grouped max scores' do
          expect(described_class.allowed)
            .to contain_exactly(eq(allowed_high_score).and(have_attributes(score: 10)))
        end
      end
    end
  end
end
