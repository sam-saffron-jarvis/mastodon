# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Rule do
  describe '.ordered_records' do
    context 'with kept and discarded rules' do
      let!(:deleted_rule) { Fabricate(:rule, deleted_at: 10.days.ago) }
      let!(:first_rule) { Fabricate(:rule, deleted_at: nil, priority: 1) }
      let!(:last_rule) { Fabricate(:rule, deleted_at: nil, priority: 10) }

      it 'finds the correct records' do
        results = described_class.ordered_records

        expect(results).to eq([first_rule, last_rule])
      end
    end
  end

  describe '#move!' do
    let!(:first_rule) { Fabricate(:rule, text: 'foo') }
    let!(:second_rule) { Fabricate(:rule, text: 'bar') }
    let!(:third_rule) { Fabricate(:rule, text: 'baz') }

    it 'moves the rules as expected' do
      expect { first_rule.move!(+1) }
        .to change { described_class.ordered_records.map(&:text) }.from(%w(foo bar baz)).to(%w(bar foo baz))

      expect { first_rule.move!(-1) }
        .to change { described_class.ordered_records.map(&:text) }.from(%w(bar foo baz)).to(%w(foo bar baz))

      expect { third_rule.move!(-1) }
        .to change { described_class.ordered_records.map(&:text) }.from(%w(foo bar baz)).to(%w(foo baz bar))

      expect { second_rule.move!(-1) }
        .to change { described_class.ordered_records.map(&:text) }.from(%w(foo baz bar)).to(%w(foo bar baz))
    end
  end

  describe '#translation_for' do
    let!(:rule) { Fabricate(:rule, text: 'This is a rule', hint: 'This is an explanation of the rule') }
    let!(:translation) { Fabricate(:rule_translation, rule: rule, text: 'Ceci est une règle', hint: 'Ceci est une explication de la règle', language: 'fr') }

    it 'returns the expected translation, including fallbacks' do
      expect(rule.translation_for(:en)).to have_attributes(text: rule.text, hint: rule.hint)
      expect(rule.translation_for(:fr)).to have_attributes(text: translation.text, hint: translation.hint)
      expect(rule.translation_for(:'fr-CA')).to have_attributes(text: translation.text, hint: translation.hint)
    end
  end

  describe '.ordered_with_translations' do
    it 'orders kept rules and retains translations from the same load' do
      later = Fabricate(:rule, priority: 10)
      earlier = Fabricate(:rule, priority: 1)
      Fabricate(:rule, priority: 0, deleted_at: 1.day.ago)
      translation = Fabricate(:rule_translation, rule: earlier, language: 'fr')

      rules = described_class.ordered_with_translations
      translation.destroy!

      expect(rules).to eq [earlier, later]
      expect(rules.first.translation_for(:'fr-CA').text).to eq translation.text
      expect(rules.last.translation_for(:'fr-CA').text).to eq later.text
    end
  end

  it 'ignores unused translation inputs when saving the rule text' do
    rule = Fabricate(:rule)

    expect(rule.update(text: 'Updated text', translations_attributes: { '0' => { language: 'fr', text: ' ' } })).to be true
    expect(rule.reload.text).to eq 'Updated text'
    expect(rule.translations).to be_empty
  end
end
