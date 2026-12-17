# frozen_string_literal: true

module Lists::Purge
  module_function

  def memberships_for_account!(account_id)
    delete_batches(account_id, ListQueries::PurgeMembershipIds, ListQueries::PurgeMembershipBatch)
  end

  # Account purge skips ordinary list feed callbacks. PostgreSQL cascades the
  # remaining memberships; the caller cleans the feeds in its existing phase.
  def owned_lists!(account_id)
    delete_batches(account_id, ListQueries::PurgeOwnedIds, ListQueries::PurgeOwnedBatch)
  end

  def feed_ids(account_id)
    ListQueries.db { |db| ListQueries::PurgeFeedIds.call(db.unprepared, account_id:) }
  end

  def delete_batches(account_id, select_ids, delete_batch)
    ListQueries.db do |db|
      # These infrequent teardown queries do not need named prepares. Delete
      # exactly the selected page without holding a transaction across pages.
      db = db.unprepared
      after = select_ids.variant(:after)
      ids = select_ids.call(db, account_id:)
      until ids.empty?
        delete_batch.call(db, account_id:, ids:)
        break if ids.size < ListQueries::PURGE_BATCH_SIZE

        ids = after.call(db, account_id:, after_id: ids.last)
      end
    end
  end
  private_class_method :delete_batches
end
