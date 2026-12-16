# frozen_string_literal: true

require 'rails_helper'

RSpec.describe BulkImport do
  describe 'ownership' do
    it 'rejects an import without an owner before inserting a row' do
      import = described_class.new(type: :lists, state: :unconfirmed)

      expect { import.save! }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(import.errors.of_kind?(:account, :required)).to be(true)
      expect(import).not_to be_persisted
    end

    it 'keeps creation, review, and failure history on the same owner', :aggregate_failures do
      owner = Fabricate(:account)
      other = Fabricate(:account)
      unconfirmed = described_class.create_for_account(owner.id, account: other, account_id: other.id, type: :lists, state: :unconfirmed)
      finished = described_class.create_for_account(owner.id, type: :lists, state: :finished)
      foreign = Fabricate(:bulk_import, account: other, state: :unconfirmed)

      expect(described_class.find_unconfirmed_for_account!(owner.id, unconfirmed.id)).to eq(unconfirmed)
      expect(described_class.find_finished_for_account!(owner.id, finished.id)).to eq(finished)
      expect { described_class.find_finished_for_account!(owner.id, unconfirmed.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { described_class.find_unconfirmed_for_account!(owner.id, foreign.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(described_class.recent_for_account(owner.id, limit: 2)).to eq([finished, unconfirmed])
      expect(described_class.recent_for_account(owner.id, limit: 1)).to eq([finished])
      expect(unconfirmed.reload.account).to eq(owner)
    end

    it 'keeps persisted row data separate from in-place edits', :aggregate_failures do
      stored = Fabricate(:bulk_import_row, data: { 'acct' => 'member@example.com', 'languages' => ['en'] })
      row = BulkImportRow.find(stored.id)

      expect(row).not_to be_changed
      row.data.fetch('languages') << 'fr'
      expect(row).to be_changed
      expect(row.changes.fetch('data').map { |value| value.fetch('languages') }).to eq([['en'], %w(en fr)])

      fresh = BulkImportRow.find(row.id)
      expect(fresh).not_to be_changed
      expect(fresh.data.fetch('languages')).to eq(['en'])
    end

    it 'exposes enum names in both dirty changes and the attributes hash', :aggregate_failures do
      import = Fabricate(:bulk_import, type: :lists, state: :unconfirmed).reload
      import.state = :scheduled

      expect(import.changes).to eq('state' => %w(unconfirmed scheduled))
      expect(import.attributes).to include('state' => 'scheduled', 'type' => 'lists')
    end

    it 'discards only stored rows belonging to the selected import' do
      import = Fabricate(:bulk_import)
      own = Fabricate(:bulk_import_row, bulk_import: import)
      foreign = Fabricate(:bulk_import_row)

      import.discard_stored_rows!

      expect(BulkImportRow.exists?(own.id)).to be false
      expect(BulkImportRow.exists?(foreign.id)).to be true
    end

    it 'removes account imports and their rows without touching other accounts' do
      owner = Fabricate(:account)
      import = Fabricate(:bulk_import, account: owner)
      own = Fabricate(:bulk_import_row, bulk_import: import)
      foreign = Fabricate(:bulk_import_row)

      owner.destroy!

      expect(described_class.exists?(import.id)).to be false
      expect(BulkImportRow.exists?(own.id)).to be false
      expect(BulkImportRow.exists?(foreign.id)).to be true
    end

    it 'does not mutate a persisted identity or delete another import’s rows' do
      original = Fabricate(:bulk_import)
      other = Fabricate(:bulk_import)
      row = Fabricate(:bulk_import_row, bulk_import: other, data: { 'acct' => 'member@example.com' })
      original.id = other.id

      expect { original.update!(original_filename: 'forged.csv') }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { original.destroy! }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(other.reload.stored_rows).to contain_exactly(row)
      expect(other.original_filename).not_to eq('forged.csv')
    end
  end

  describe 'standalone lifecycle', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'stores row data as JSON objects on both insert paths', :aggregate_failures do
      import = Fabricate(:bulk_import)
      data = { 'acct' => 'person@example.com', 'languages' => %w(en fr) }
      connection = ApplicationRecord.lease_connection

      ids = with_standalone_writer do
        row = Fabricate(:bulk_import_row, bulk_import: import, data: data)
        inserted = BulkImportRow.store_for_import(import.id, [data]).sole
        [row.id, inserted.id]
      end

      ids.each do |id|
        stored = connection.select_one(<<~SQL.squish)
          SELECT jsonb_typeof(data) AS kind, data->>'acct' AS acct
          FROM bulk_import_rows WHERE id = #{connection.quote(id)}
        SQL

        expect(stored).to eq('kind' => 'object', 'acct' => data.fetch('acct'))
        expect(BulkImportRow.find(id).data).to eq(data)
      end
    end

    it 'claims a scheduled import once and consumes successful rows exactly once', :aggregate_failures do
      import = Fabricate(:bulk_import, state: :unconfirmed, total_items: 2)
      first = Fabricate(:bulk_import_row, bulk_import: import, data: { 'acct' => 'first@example.com' })
      second = Fabricate(:bulk_import_row, bulk_import: import, data: { 'acct' => 'second@example.com' })
      other = Fabricate(:bulk_import)
      foreign = Fabricate(:bulk_import_row, bulk_import: other, data: { 'acct' => 'foreign@example.com' })
      owner = import.account

      with_standalone_writer do
        expect { import.schedule_for!(other.account) }.to raise_error(Mastodon::Persistence::RecordNotFound)
        import.schedule_for!(owner)
        expect { import.cancel_for!(owner) }.to raise_error(Mastodon::Persistence::RecordNotFound)
        expect(described_class.start_scheduled(import.id)).to be_state_in_progress
        expect(described_class.start_scheduled(import.id)).to be_nil
        expect(described_class.progress!(import.id, row_id: foreign.id, imported: true)).to eq(0)
        expect(described_class.progress!(import.id, row_id: first.id, imported: true)).to eq(1)
        expect(described_class.progress!(import.id, row_id: first.id, imported: true)).to eq(0)
        expect(described_class.progress!(import.id, row_id: second.id, imported: false)).to eq(1)
      end

      expect(import.reload).to have_attributes(state: 'finished', processed_items: 2, imported_items: 1, finished_at: be_present)
      expect(import.stored_rows).to contain_exactly(second)
      expect(other.stored_rows).to contain_exactly(foreign)
    end

    it 'deletes its rows with the parent and keeps all rows on rollback', :aggregate_failures do
      import = Fabricate(:bulk_import)
      row = Fabricate(:bulk_import_row, bulk_import: import, data: { 'acct' => 'member@example.com' })
      other = Fabricate(:bulk_import)
      foreign = Fabricate(:bulk_import_row, bulk_import: other, data: { 'acct' => 'foreign@example.com' })

      with_standalone_writer do |source|
        source.transaction do
          import.destroy!
          expect(BulkImportRow.exists?(row.id)).to be(false)
          raise Mastodon::Persistence::Rollback
        end
        expect(described_class.exists?(import.id)).to be(true)
        expect(BulkImportRow.exists?(row.id)).to be(true)
        expect(import).to be_persisted
        import.destroy!
      end

      expect(described_class.exists?(import.id)).to be(false)
      expect(BulkImportRow.exists?(row.id)).to be(false)
      expect(BulkImportRow.exists?(foreign.id)).to be(true)
    end
  end

  describe 'Validations' do
    subject { Fabricate.build :bulk_import }

    it { is_expected.to validate_presence_of(:type) }
  end

  describe 'Import retention' do
    context 'when imports have passed the archive period' do
      let!(:old_import) { Fabricate :bulk_import, created_at: 1.month.ago }
      let!(:new_import) { Fabricate :bulk_import, created_at: 1.day.ago }

      it 'removes archived imports and leaves newer imports' do
        Vacuum::ImportsVacuum.new.perform

        expect(described_class.exists?(old_import.id)).to be false
        expect(described_class.exists?(new_import.id)).to be true
      end
    end

    context 'when unconfirmed imports have passed the confirmation period' do
      let!(:old_unconfirmed_import) { Fabricate :bulk_import, created_at: 1.hour.ago, state: :unconfirmed }
      let!(:old_scheduled_import) { Fabricate :bulk_import, created_at: 1.hour.ago, state: :scheduled }
      let!(:new_unconfirmed_import) { Fabricate :bulk_import, created_at: 1.minute.ago, state: :unconfirmed }

      it 'removes overdue unconfirmed imports but retains scheduled and still-reviewable imports' do
        Vacuum::ImportsVacuum.new.perform

        expect(described_class.exists?(old_unconfirmed_import.id)).to be false
        expect(described_class.exists?(old_scheduled_import.id)).to be true
        expect(described_class.exists?(new_unconfirmed_import.id)).to be true
      end
    end
  end

  describe '#failure_count' do
    subject { described_class.new(processed_items: 100, imported_items: 90).failure_count }

    it { is_expected.to eq(10) }
  end

  describe '#processing_complete?' do
    subject { Fabricate.build :bulk_import, processed_items:, total_items: }

    context 'when processed and total are the same' do
      let(:processed_items) { 100 }
      let(:total_items) { 100 }

      it { is_expected.to be_processing_complete }
    end

    context 'when processed and total are not the same' do
      let(:processed_items) { 100 }
      let(:total_items) { 200 }

      it { is_expected.to_not be_processing_complete }
    end
  end
end
