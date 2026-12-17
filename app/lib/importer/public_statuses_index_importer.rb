# frozen_string_literal: true

class Importer::PublicStatusesIndexImporter < Importer::BaseImporter
  def import!
    StatusSearchSource.each_public_candidate_batch(limit: @batch_size) do |ids|
      in_work_unit(ids) do |status_ids|
        # A candidate can stop qualifying while waiting for this work unit.
        bulk = build_bulk_body(StatusSearchSource.public_documents(ids: status_ids))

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
    PublicStatusesIndex
  end
end
