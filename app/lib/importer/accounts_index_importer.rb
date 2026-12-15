# frozen_string_literal: true

class Importer::AccountsIndexImporter < Importer::BaseImporter
  def import!
    AccountMaintenance.searchable_batches(limit: @batch_size).each do |tmp|
      in_work_unit(tmp) do |accounts|
        AccountStat.preload_for_accounts(accounts)
        bulk = build_bulk_body(accounts)

        indexed = bulk.size
        deleted = 0

        Chewy::Index::Import::BulkRequest.new(index).perform(bulk)

        [indexed, deleted]
      end
    end

    wait!
  end

  private

  def index
    AccountsIndex
  end
end
