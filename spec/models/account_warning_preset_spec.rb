# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountWarningPreset do
  describe 'Validations' do
    it { is_expected.to validate_presence_of(:text) }
  end

  describe '.alphabetic' do
    it 'returns records in order of title and text' do
      third = Fabricate(:account_warning_preset, title: 'bbb', text: 'bbb')
      first = Fabricate(:account_warning_preset, title: 'aaa', text: 'aaa')
      second = Fabricate(:account_warning_preset, title: 'bbb', text: 'aaa')

      expect(described_class.alphabetic).to eq([first, second, third])
    end
  end

  describe '.for_moderation_form' do
    it 'fetches only the dropdown fields in one statement' do
      preset = Fabricate(:account_warning_preset)
      options = nil

      expect(statement_dispatches { options = described_class.for_moderation_form }).to eq(1)
      expect(options.sole.to_h).to eq(id: preset.id, title: preset.title, text: preset.text, action_category: preset.action_category)
    end
  end
end
