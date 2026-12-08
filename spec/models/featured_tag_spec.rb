# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FeaturedTag do
  describe '#sign?' do
    it { expect(described_class.new).to be_sign }
  end

  describe '#display_name' do
    subject { featured_tag.display_name }

    context 'with a name value present on the featured tag' do
      let(:featured_tag) { described_class.new(name: 'FeaturedTagName') }

      it { is_expected.to eq('FeaturedTagName') }
    end

    context 'with a missing name value but a present linked tag' do
      let(:tag) { Fabricate.build(:tag, display_name: 'LinkedTagDisplayName') }
      let(:featured_tag) { described_class.new(name: nil, tag: tag) }

      it { is_expected.to eq('LinkedTagDisplayName') }
    end
  end

  describe 'attribute casting' do
    it 'casts JSONB timestamps and keeps string-name access' do
      featured_tag = described_class.new(
        'id' => '12',
        'account_id' => '3',
        'tag_id' => '4',
        'statuses_count' => '5',
        'last_status_at' => '2026-12-01T10:00:00.000000Z'
      )

      expect(featured_tag.id).to eq(12)
      expect(featured_tag.statuses_count).to eq(5)
      expect(featured_tag.last_status_at).to be_within(0.1).of(Time.utc(2026, 12, 1, 10))
      expect(featured_tag[:statuses_count]).to eq(5)
    end
  end
end
