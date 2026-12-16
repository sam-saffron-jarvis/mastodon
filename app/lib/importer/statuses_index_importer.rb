# frozen_string_literal: true

class Importer::StatusesIndexImporter < Importer::BaseImporter
  def import!
    # The idea is that instead of iterating over all statuses in the database
    # and calculating the searchable_by for each of them (majority of which
    # would be empty), we approach the index from the other end

    import_candidates(StatusSearchSource::Queries::LocalCandidateRows, local: true)
    import_candidates(StatusSearchSource::Queries::LocalMentionRows)
    FavouriteRepository.each_local_batch(limit: @batch_size) { |rows| index_batch(rows) }
    PollVoteRepository.each_local_voted_status_batch(limit: @batch_size) { |rows| index_batch(rows) }

    BookmarkRepository.each_local_batch(limit: @batch_size) do |rows|
      index_batch(rows)
    end

    wait!
  end

  private

  def index_batch(tmp)
    in_work_unit(tmp.map(&:status_id)) do |status_ids|
      deleted = 0

      to_index = StatusSearchSource.private_documents(ids: status_ids)
      crutches = Chewy::Index::Crutch::Crutches.new(index, to_index)
      bulk = to_index.map do |object|
        # A status can lose its last interaction before this work unit starts.
        if object.searchable_by.empty?
          deleted += 1
          { delete: { _id: object.id } }
        else
          { index: { _id: object.id, data: index.compose(object, crutches, fields: []) } }
        end
      end

      indexed = bulk.size - deleted

      Chewy::Index::Import::BulkRequest.new(index).perform(bulk)

      [indexed, deleted]
    end
  end

  def index
    StatusesIndex
  end

  def import_candidates(query, **binds)
    # Keep the existing CLI batch-size coercion and stop condition.
    limit = @batch_size.to_i
    after_id = nil
    loop do
      rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if after_id.nil?
          query.call(db, **binds, limit: limit)
        else
          query.variant(:after).call(db, **binds, after_id: after_id, limit: limit)
        end
      end
      break if rows.empty?

      # Advance by the source row, not the original status ID of a boost.
      after_id = rows.last.id
      index_batch(rows)
      break unless rows.size == @batch_size
    end
  end
end
