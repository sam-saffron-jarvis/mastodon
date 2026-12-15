# frozen_string_literal: true

class Importer::TagsIndexImporter < Importer::BaseImporter
  def import!
    each_listable_tag_batch do |tmp|
      in_work_unit(tmp) do |tags|
        bulk = build_bulk_body(tags)

        indexed = bulk.size
        deleted = 0

        Chewy::Index::Import::BulkRequest.new(index).perform(bulk)

        [indexed, deleted]
      end
    end

    wait!
  end

  private

  def each_listable_tag_batch
    limit = @batch_size.to_i
    after_id = nil
    query = StatusGraphQueries::ChewyTagsBatch
    loop do
      rows = Tag.read do |db|
        after_id ? query.variant(:after).call(db, limit: limit, after_id: after_id) : query.call(db, limit: limit)
      end
      break if rows.empty?

      after_id = rows.last.id
      yield rows.map { |row| Tag.instantiate(row.to_h) }
      break unless rows.size == @batch_size
    end
  end

  def index
    TagsIndex
  end
end
