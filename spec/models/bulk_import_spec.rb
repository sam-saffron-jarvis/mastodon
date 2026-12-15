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

    it 'keeps a scoped builder and reused history on the same owner', :aggregate_failures do
      owner = Fabricate(:account)
      other = Fabricate(:account)
      history = described_class.where(account_id: owner.id)
      unconfirmed = history.create!(account: other, account_id: other.id, type: :lists, state: :unconfirmed)
      finished = history.create!(type: :lists, state: :finished)
      foreign = Fabricate(:bulk_import, account: other)

      expect(history.state_unconfirmed.to_a).to contain_exactly(unconfirmed)
      expect(history.state_finished.to_a).to contain_exactly(finished)
      expect { history.find(foreign.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(history.to_a).to contain_exactly(unconfirmed, finished)
      expect(unconfirmed.reload.account).to eq(owner)
    end

    it 'does not mutate a persisted identity or delete another import’s rows' do
      original = Fabricate(:bulk_import)
      other = Fabricate(:bulk_import)
      row = other.rows.create!(data: { 'acct' => 'member@example.com' })
      original.id = other.id

      expect { original.update!(original_filename: 'forged.csv') }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect { original.destroy! }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(other.reload.rows.to_a).to contain_exactly(row)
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
        row = import.rows.create!(data: data)
        inserted = BulkImportRow.insert_all!([{ bulk_import_id: import.id, data: data }]).sole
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
      first = import.rows.create!(data: { 'acct' => 'first@example.com' })
      second = import.rows.create!(data: { 'acct' => 'second@example.com' })
      other = Fabricate(:bulk_import)
      foreign = other.rows.create!(data: { 'acct' => 'foreign@example.com' })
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
      expect(import.rows.to_a).to contain_exactly(second)
      expect(other.rows.to_a).to contain_exactly(foreign)
    end

    it 'deletes its rows with the parent and keeps all rows on rollback', :aggregate_failures do
      import = Fabricate(:bulk_import)
      row = import.rows.create!(data: { 'acct' => 'member@example.com' })
      other = Fabricate(:bulk_import)
      foreign = other.rows.create!(data: { 'acct' => 'foreign@example.com' })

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

  describe 'Scopes' do
    describe '.archival_completed' do
      let!(:old_import) { Fabricate :bulk_import, created_at: 1.month.ago }
      let!(:new_import) { Fabricate :bulk_import, created_at: 1.day.ago }

      it 'returns imports which have passed the archive window period' do
        expect(described_class.archival_completed)
          .to include(old_import)
          .and not_include(new_import)
      end
    end

    describe '.confirmation_missed' do
      let!(:old_unconfirmed_import) { Fabricate :bulk_import, created_at: 1.week.ago, state: :unconfirmed }
      let!(:old_scheduled_import) { Fabricate :bulk_import, created_at: 1.week.ago, state: :scheduled }
      let!(:new_unconfirmed_import) { Fabricate :bulk_import, created_at: 1.minute.ago, state: :unconfirmed }

      it 'returns imports which have passed the confirmation window without confirming' do
        expect(described_class.confirmation_missed)
          .to include(old_unconfirmed_import)
          .and not_include(old_scheduled_import)
          .and not_include(new_unconfirmed_import)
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
