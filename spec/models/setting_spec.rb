# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Setting do
  describe '#to_param' do
    let(:setting) { Fabricate(:setting, var: var) }
    let(:var)     { 'var' }

    it 'returns setting.var' do
      expect(setting.to_param).to eq var
    end
  end

  describe '.record_for_editing' do
    it 'keeps an unsaved key out of storage until it is updated' do
      record = described_class.record_for_editing(:standalone_spec_setting)

      expect(record).to be_new_record
      expect(described_class.find_by(var: :standalone_spec_setting)).to be_nil

      record.update!(value: false)

      saved = described_class.record_for_editing(:standalone_spec_setting)
      expect(saved).to have_attributes(id: record.id, value: false)
      expect(described_class['standalone_spec_setting']).to be false
    end
  end

  describe 'the legacy registration setting migration' do
    before { require Rails.root.join('db/migrate/20190314181829_migrate_open_registrations_setting') }

    it 'migrates closed registrations in both directions using stored values' do
      described_class['open_registrations'] = false
      migration = MigrateOpenRegistrationsSetting.new

      migration.up
      expect(described_class.find_by(var: 'registrations_mode').value).to eq('none')

      described_class['registrations_mode'] = 'open'
      migration.down
      expect(described_class.find_by(var: 'open_registrations').value).to be true
    end
  end

  describe '.[]' do
    let(:key)         { 'key' }
    let(:cache_key)   { 'cache-key' }
    let(:cache_value) { 'cache-value' }

    before do
      allow(described_class).to receive(:cache_key).with(key).and_return(cache_key)
    end

    context 'when Rails.cache does not exists' do
      before do
        allow(described_class).to receive(:default_settings).and_return(default_settings)

        Fabricate(:setting, var: key, value: 42) if save_setting

        Rails.cache.delete(cache_key)
      end

      let(:default_value)    { 'default_value' }
      let(:default_settings) { { key => default_value } }
      let(:save_setting)     { true }

      context 'when the setting has been saved to database' do
        it 'returns the value from database' do
          notifications = capture_notifications('sql.qsql.setting') do
            expect(described_class[key]).to eq 42
          end

          expect(notifications.map { |event| event.payload[:label] }).to eq(['SettingQueries::ByKey'])
        end

        it 'distinguishes a stored nil from a missing row' do
          described_class[key] = nil
          Rails.cache.delete(cache_key)

          expect(described_class[key]).to be_nil
        end

        it 'preserves permitted YAML values' do
          value = { setting: :enabled }.with_indifferent_access
          described_class[key] = value
          Rails.cache.delete(cache_key)

          expect(described_class[key]).to eql(value)
        end
      end

      context 'when the setting has not been saved to database' do
        let(:save_setting) { false }

        it 'returns default_settings[key]' do
          expect(described_class[key]).to be default_settings[key]
        end
      end
    end

    context 'when Rails.cache exists' do
      before do
        Rails.cache.write(cache_key, cache_value)
      end

      it 'does not query the database' do
        notifications = capture_notifications(/\Asql\.(?:active_record|qsql(?:\.setting)?)\z/) do
          described_class[key]
        end

        expect(notifications).to be_empty
      end

      it 'returns the cached value' do
        expect(described_class[key]).to eq cache_value
      end
    end
  end
end
