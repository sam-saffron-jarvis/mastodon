# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RuleTranslation do
  describe 'Rule ownership' do
    it 'persists and loads the corresponding rule' do
      rule = Fabricate(:rule)
      translation = Fabricate(:rule_translation, rule:)

      expect(translation.reload.rule).to eq(rule)
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :rule_translation }

    it { is_expected.to validate_presence_of(:language, :text) }
    it { is_expected.to validate_length_of(:text).is_at_most(Rule::TEXT_SIZE_LIMIT) }

    it 'requires the language to be unique for the same rule, not across different rules' do
      existing = Fabricate(:rule_translation, language: 'en')
      duplicate = Fabricate.build(:rule_translation, rule: existing.rule, language: 'en')
      other_rule = Fabricate.build(:rule_translation, rule: Fabricate(:rule), language: 'en')

      expect(existing.reload).to be_valid
      expect(duplicate).to be_invalid
      expect(duplicate.errors.added?(:language, :taken)).to be true
      expect(other_rule).to be_valid
    end
  end

  describe 'translations selected for a rule' do
    let(:rule) { Fabricate(:rule) }
    let!(:matching) { Fabricate(:rule_translation, rule:, language: 'en') }
    let!(:missing) { Fabricate(:rule_translation, rule:, language: 'es') }

    it 'selects the base language' do
      expect(rule.translation_for('en')).to eq(matching)
    end

    it 'selects the matching base language for a regional locale' do
      expect(rule.translation_for('en-US')).to eq(matching)
    end

    it 'presents saved translations in language order without mixing in translations of other rules' do
      regional = Fabricate(:rule_translation, rule:, language: 'en-US')
      Fabricate(:rule_translation, language: 'de')

      expect(described_class.for_rule(rule.id)).to eq([matching, regional, missing])
    end
  end

  describe '.languages' do
    let(:discarded_rule) { Fabricate :rule, deleted_at: 5.days.ago }
    let(:kept_rule) { Fabricate :rule }

    before do
      Fabricate :rule_translation, rule: discarded_rule, language: 'en'
      Fabricate :rule_translation, rule: kept_rule, language: 'es'
      Fabricate :rule_translation, language: 'fr'
      Fabricate :rule_translation, language: 'es'
    end

    it 'returns ordered distinct languages connected to non-discarded rules' do
      expect(described_class.languages)
        .to be_an(Array)
        .and eq(%w(es fr))
    end
  end
end
