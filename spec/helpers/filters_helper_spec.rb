# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FiltersHelper do
  describe '#filter_keyword_preview' do
    subject { helper.filter_keyword_preview(words, count: count) }

    let(:words) { ['<One>'] }
    let(:count) { words.size }

    it 'escapes keyword text' do
      expect(subject).to eq('&lt;One&gt;')
    end

    context 'with more keywords than the preview' do
      let(:words) { %w(One Two Three Four Five) }
      let(:count) { 10 }

      it { is_expected.to eq('One, Two, Three, Four, Five, …') }
    end
  end
end
