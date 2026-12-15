# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::ActionLog do
  describe '#action' do
    it 'returns action' do
      action_log = described_class.new(action: 'hoge')
      expect(action_log.action).to be :hoge
    end
  end

  describe 'persisted moderation changes', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'keeps false and nested values queryable as JSON instead of a quoted string' do
      actor = Fabricate(:account)
      changes = { 'usable' => false, 'details' => { 'labels' => ['test'] } }
      record = with_standalone_writer do
        described_class.create!(account: actor, action: :update, recorded_changes: changes, recorded_changes_format: 'tags_format_1.0')
      end
      expect(described_class.find(record.id).recorded_changes).to eq(changes)
      shape = ApplicationRecord.with_connection do |connection|
        connection.raw_connection.exec_params("SELECT jsonb_typeof(recorded_changes), recorded_changes ->> 'usable' FROM admin_action_logs WHERE id = $1", [record.id]).values.first
      end
      expect(shape).to eq(%w(object false))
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
