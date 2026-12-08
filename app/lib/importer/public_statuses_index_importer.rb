# frozen_string_literal: true

class Importer::PublicStatusesIndexImporter < Importer::BaseImporter
  def import!
    StatusSearchSource.each_public_candidate_batch(limit: @batch_size) do |ids|
      in_work_unit(ids) do |status_ids|
        # Keep Chewy's AR document composer as the explicit reload boundary.
        # A candidate can stop qualifying while waiting for this work unit.
        bulk = ActiveRecord::Base.connection_pool.with_connection do
          build_bulk_body(index.adapter.default_scope.where(id: status_ids))
        end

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
