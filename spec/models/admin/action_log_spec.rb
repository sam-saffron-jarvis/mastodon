# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::ActionLog do
  describe '#action' do
    it 'returns action' do
      action_log = described_class.new(action: 'hoge')
      expect(action_log.action).to be :hoge
    end
  end

  describe '#target' do
    it 'loads stored targets through their explicit find methods' do
      announcement = Fabricate(:announcement)
      terms = Fabricate(:terms_of_service)

      announcement_log = Fabricate(:action_log, target: announcement)
      terms_log = Fabricate(:action_log, target: terms)

      expect(described_class.find(announcement_log.id).target).to eq announcement
      expect(described_class.find(terms_log.id).target).to eq terms
    end

    it 'leaves deleted targets and unknown types without a record' do
      expect(described_class.new(target_type: 'Announcement', target_id: -1).target).to be_nil
      expect(described_class.new(target_type: 'UnexpectedModel', target_id: 1).target).to be_nil
    end
  end
end
