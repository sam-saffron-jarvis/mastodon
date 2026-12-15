# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PreviewCardTrend do
  it_behaves_like 'RankedTrend'

  describe 'persisted associations' do
    it 'requires a preview card' do
      trend = Fabricate.build(:preview_card_trend, preview_card: nil)

      expect(trend.save).to be(false)
      expect(trend.errors.of_kind?(:preview_card, :blank)).to be(true)
      expect(trend).to be_new_record
    end

    it 'loads the associated preview card from storage' do
      trend = Fabricate(:preview_card_trend)
      persisted = described_class.find(trend.id)

      expect(persisted.preview_card).to eq(trend.preview_card)
    end
  end
end
