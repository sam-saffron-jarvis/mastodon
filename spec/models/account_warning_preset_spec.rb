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
end
