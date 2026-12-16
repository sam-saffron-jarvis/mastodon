# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AccountWarningPreset do
  it 'is not an ActiveRecord model' do
    expect(described_class.ancestors).to_not include(ApplicationRecord)
    expect(described_class.superclass).to eq(Object)
  end

  describe 'validations' do
    it 'requires text and a known action category' do
      expect(described_class.new(text: '')).to_not be_valid
      expect(described_class.new(text: 'x', action_category: 'bogus')).to_not be_valid
      expect(described_class.new(text: 'x', action_category: 'all_actions')).to be_valid
    end
  end

  describe 'persistence' do
    it 'inserts, updates, reloads and destroys through explicit statements' do
      preset = described_class.new(title: 'Title', text: 'Body', action_category: 'none')

      expect { preset.save! }
        .to change(described_class, :count).by(1)
      expect(preset).to be_persisted
      expect(preset.id).to be_present
      expect(preset.created_at).to eq(preset.updated_at)

      original_updated_at = preset.updated_at
      travel_to(1.hour.from_now) do
        preset.update!(text: 'Changed')

        expect(preset.reload.text).to eq('Changed')
        expect(preset.updated_at).to be > original_updated_at
      end

      expect { preset.destroy! }
        .to change(described_class, :count).by(-1)
      expect(preset).to_not be_persisted
      expect(preset).to be_destroyed
      expect { preset.reload }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it 'does not issue SQL or touch updated_at for a no-op update' do
      preset = described_class.new(text: 'Body').tap(&:save!)
      original_updated_at = preset.reload.updated_at

      travel_to(1.hour.from_now) do
        expect(statement_dispatches { preset.update!(text: 'Body') }).to eq(0)

        expect(preset.reload.updated_at).to eq(original_updated_at)
      end
    end

    it 'preserves updates committed after an independent load when they change different fields' do
      preset = described_class.new(title: 'original title', text: 'original text').tap(&:save!)
      first = described_class.find(preset.id)
      second = described_class.find(preset.id)

      first.update!(title: 'first admin title')
      second.update!(text: 'second admin text')

      expect(preset.reload).to have_attributes(title: 'first admin title', text: 'second admin text')
    end

    it 'persists an in-place text edit without reapplying a stale title' do
      original = described_class.new(title: 'Original', text: 'Body').tap(&:save!)
      editor = described_class.find(original.id)
      original.update!(title: 'New title')

      editor.text << ' edited'
      events = capture_notifications('sql.qsql') { editor.save! }

      expect(events.map { |event| event.payload[:label] }).to eq(['AccountWarningPresetQueries::Update[text]'])
      expect(editor.reload).to have_attributes(title: 'New title', text: 'Body edited')
    end

    it 'rolls an edit and deletion back with the caller transaction' do
      preset = described_class.new(text: 'Keep me').tap(&:save!)

      ApplicationRecord.transaction(requires_new: true) do
        preset.update!(text: 'Changed')
        preset.destroy!
        raise ActiveRecord::Rollback
      end

      expect(preset.reload).to have_attributes(text: 'Keep me', persisted?: true)
    end

    it 'keeps an assigned primary key and does not consume the sequence' do
      preset = described_class.new(id: 9_001, text: 'Assigned')
      expect(preset).to_not be_persisted

      preset.save!

      expect(preset.id).to eq(9_001)
      expect(preset).to be_persisted
    end

    it 'raises the stock adapter error for a null title' do
      preset = described_class.new(title: nil, text: 'Body')

      expect { preset.save! }.to raise_error(ActiveRecord::NotNullViolation)
    end
  end

  describe 'standalone admin persistence', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'creates, edits and removes a preset with the deployed grants' do
      with_standalone_writer do
        preset = described_class.new(id: 9_001, title: 'Notice', text: 'Original')
        preset.save!
        original = described_class.find(preset.id)

        preset.update!(title: 'Action', text: 'New text', action_category: 'suspend')
        original.update!(text: 'Follow-up text')
        expect(preset.reload).to have_attributes(title: 'Action', text: 'Follow-up text', action_category: 'suspend')

        preset.destroy!
        expect { described_class.find(preset.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      end
    end
  end

  describe '.find' do
    it 'returns a persisted value object' do
      preset = described_class.new(text: 'Find me').tap(&:save!)

      found = described_class.find(preset.id.to_s)

      expect(found).to eq(preset)
      expect(found).to be_persisted
      expect(found.text).to eq('Find me')
    end

    it 'raises the stock RecordNotFound messages' do
      expect { described_class.find(999_999) }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find AccountWarningPreset with 'id'=999999")
      expect { described_class.find(nil) }
        .to raise_error(ActiveRecord::RecordNotFound, "Couldn't find AccountWarningPreset without an ID")
    end

    it 'supports the stock array and multiple-id forms' do
      first = described_class.new(text: 'One').tap(&:save!)
      second = described_class.new(text: 'Two').tap(&:save!)

      expect(described_class.find([first.id, second.id])).to contain_exactly(first, second)
      expect(described_class.find(first.id, second.id)).to contain_exactly(first, second)
      expect(described_class.find([])).to eq([])
    end
  end

  describe '#action_category?' do
    it 'matches the retired string predicate' do
      expect(described_class.new(action_category: 'all_actions').action_category?).to be true
      expect(described_class.new(action_category: '').action_category?).to be false
      expect(described_class.new(action_category: ' ').action_category?).to be false
      expect(described_class.new(action_category: nil).action_category?).to be false
    end
  end
end
