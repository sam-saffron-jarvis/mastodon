# frozen_string_literal: true

require 'rails_helper'

RSpec.describe TagTrend do
  it_behaves_like 'RankedTrend'

  describe 'persisted associations' do
    it 'requires a tag' do
      trend = Fabricate.build(:tag_trend, tag: nil)

      expect(trend.save).to be(false)
      expect(trend.errors.of_kind?(:tag, :blank)).to be(true)
      expect(trend).to be_new_record
    end

    it 'loads the associated tag from storage' do
      trend = Fabricate(:tag_trend)
      persisted = described_class.find(trend.id)

      expect(persisted.tag).to eq(trend.tag)
    end
  end
end
