# frozen_string_literal: true

class Importer::StatusesIndexImporter < Importer::BaseImporter
  def import!
    # The idea is that instead of iterating over all statuses in the database
    # and calculating the searchable_by for each of them (majority of which
    # would be empty), we approach the index from the other end

    import_local_statuses
    import_scope(local_mentions_scope)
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

      bulk = ActiveRecord::Base.connection_pool.with_connection do
        to_index = index.adapter.default_scope.where(id: status_ids)
        crutches = Chewy::Index::Crutch::Crutches.new index, to_index
        to_index.map do |object|
          # This is unlikely to happen, but the post may have been
          # un-interacted with since it was queued for indexing
          if object.searchable_by.empty?
            deleted += 1
            { delete: { _id: object.id } }
          else
            { index: { _id: object.id, data: index.compose(object, crutches, fields: []) } }
          end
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

  def import_scope(scope)
    scope.reorder(nil).find_in_batches(batch_size: @batch_size) { |rows| index_batch(rows) }
  end

  def local_mentions_scope
    Mention.where(account: Account.local, silent: false).select(:id, :status_id)
  end

  def import_local_statuses
    query = PrivateStatusSearchQueries::LocalCandidateRows
    # Active Record coerces LIMIT, but compares the page size to the original value.
    limit = @batch_size.to_i
    after_id = nil
    loop do
      rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if after_id.nil?
          query.call(db, local: true, limit: limit)
        else
          query.variant(:after).call(db, local: true, after_id: after_id, limit: limit)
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
