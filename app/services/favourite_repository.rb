# frozen_string_literal: true

class FavouriteRepository
  Queries = Favourites::Queries
  PageEntry = Data.define(:id, :status)

  class << self
    def find(account_id:, status_id:)
      row = run(Queries::Find, account_id: bigint(account_id), status_id: bigint(status_id))
      FavouriteEntry.new(row) if row
    end

    def exists?(account_id:, status_id:)
      run(Queries::Exists, account_id: account_id, status_id: status_id)
    end

    def fetch_entry(id)
      row = run(Queries::ById, id: bigint(id))
      FavouriteEntry.new(row) if row
    end

    def last
      row = run(Queries::Last)
      FavouriteEntry.new(row) if row
    end

    def preload_statuses(ids)
      rows = run(Queries::ByIds, ids: ids)
      statuses = Status.by_ids(rows.map(&:status_id)).index_by(&:id)
      rows.to_h do |row|
        entry = FavouriteEntry.new(row)
        entry.status = statuses[row.status_id]
        [entry.id, entry]
      end
    end

    def status_ids(account_id, status_ids)
      ids = status_ids.filter_map { |status_id| bigint(status_id) }
      return [] if ids.empty?

      run(Queries::StatusIds, account_id: bigint(account_id), status_ids: ids).map(&:status_id)
    end

    def account_ids(status_id)
      run(Queries::AccountIds, status_id: status_id).map(&:account_id)
    end

    def local_account_ids(status_id)
      run(Queries::LocalAccountIds, status_id: status_id).map(&:account_id)
    end

    def count_for(status_id, since: nil)
      since ? run(Queries::RecentCount, status_id: status_id, since: since) : run(Queries::Count, status_id: status_id)
    end

    def page(account_id, limit, cursors)
      ascending = cursors[:min_id].present?
      lower = ascending ? cursors[:min_id] : cursors[:since_id]
      max = cursors[:max_id]
      query = ascending ? Queries::PageUp : Queries::PageDown
      max_id = cursor(max)
      lower_id = cursor(lower)
      binds = { account_id: account_id, limit: limit }
      binds[:max_id] = max_id if max.present?
      binds[:lower_id] = lower_id if lower.present?
      variants = []
      variants << :after if binds.key?(:lower_id)
      variants << :before if binds.key?(:max_id)
      rows = run(variants.empty? ? query : query.variant(*variants), **binds)
      rows.reverse! if ascending
      rows.map { |row| PageEntry.new(row.favourite_cursor, Status.instantiate(row.to_h.except(:favourite_cursor))) }
    end

    def create!(account:, status:)
      status = status.reblog if status&.reblog?
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        validate_associations!(account, status)
        row = insert_row!(db, account, status)
        change_counter(db, transaction, status, 1)
        update_index(status)

        entry = FavouriteEntry.new(row, account:, status:)
        transaction.after_commit do
          announce_trend(status)
          yield entry if block_given?
        end
        entry
      end
    rescue PG::UniqueViolation => e
      raise Mastodon::Persistence::RecordNotUnique, e.message
    end

    def remove_for_pair(account, status, &after_commit)
      remove(account_id: bigint(account.id), status_id: bigint(status.id), account:, status:, &after_commit)
    end

    def destroy(entry, account: nil, status: entry.status, bang: true, &after_commit)
      return unless entry.id

      remove(account_id: entry.account_id, status_id: entry.status_id, entry:, account:, status:, bang:, &after_commit)
    end

    def destroy_for_status(status)
      run(Queries::ByStatus, status_id: status.id).each { |row| destroy(FavouriteEntry.new(row), status: status) }
    end

    def destroy_for_account(account)
      # Dependent destroys execute inside the parent transaction.
      each_account_batch(account.id) do |rows|
        rows.each { |row| destroy(FavouriteEntry.new(row), account: account) }
      end
    end

    def each_account_batch(account_id, limit: 1000, &block)
      batches(Queries::AccountBatch, limit, account_id: account_id, &block)
    end

    def each_local_batch(limit:, &block)
      # Thor accepts decimal batch sizes. Stock trims the SQL LIMIT but
      # compares the page length with the original size before continuing.
      sql_limit = limit.is_a?(Float) ? limit.to_i : limit
      batches(Queries::LocalBatch, limit, sql_limit: sql_limit, &block)
    end

    def each_purge_batch(account_id, limit: 1000)
      Qsql.source.with(connection_owner: ApplicationRecord) do |connection|
        db = connection.unprepared
        after_id = nil
        loop do
          ids = if after_id
                  Queries::PurgeIds.variant(:after).call(db, account_id: account_id, limit: limit, after_id: after_id)
                else
                  Queries::PurgeIds.call(db, account_id: account_id, limit: limit)
                end
          break if ids.empty?

          # Stock in_batches selects IDs in PK order, then plucks statuses
          # without ORDER BY. Keep that order for Chewy and cache invalidation.
          yield Queries::PurgeStatusIds.call(db, account_id: account_id, ids: ids)
          Queries::Purge.call(db, account_id: account_id, ids: ids)
          break if ids.size < limit

          after_id = ids.last
        end
      end
    end

    def reattribute(old_account_id, account_id)
      each_account_batch(old_account_id) do |rows|
        rows.each do |row|
          ApplicationRecord.transaction(requires_new: true) do
            next if run(Queries::Reattribute, id: row.id, account_id: account_id, old_account_id: old_account_id, now: Time.current.floor(6)).zero?

            update_index(Status.find_by(id: row.status_id))
          end
        rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
          next
        end
      end
    end

    def bigint(value)
      value = value.id if value.respond_to?(:id)
      cursor(value)
    rescue ActiveModel::RangeError
      nil
    end

    def cursor(value)
      StatusGraph::Record::ID_TYPE.serialize(value)
    end

    private

    def remove(account_id:, status_id:, account:, status:, entry: nil, bang: true, &after_commit)
      Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        # Capture the current pair, or only the exact previously inspected row
        # for callers holding a snapshot. Neither path has a lookup/lock gap.
        locked = Queries::Lock.call(db, account_id:, status_id:, id: entry&.id)
        next unless locked

        entry ||= FavouriteEntry.new(locked, account:, status:)
        # Look up the dependent after any lock wait, so notifications that
        # committed while waiting are visible to the destroy callback.
        notification = Notification.for_activity(entry)
        if notification && !notification.destroy
          raise Mastodon::Persistence::RecordNotDestroyed.new('Failed to destroy favourite notification', notification) if bang

          raise Mastodon::Persistence::Rollback
        end

        Queries::Delete.call(db, id: entry.id)
        update_index(status)
        change_counter(db, transaction, status, -1) if status
        if status&.account_id == account_id
          account ||= entry.account
          account.statuses_cleanup_policy&.invalidate_last_inspected(status, :unfav) if account&.local?
        end
        transaction.after_commit { after_commit.call(entry) } if after_commit
        entry
      end
    end

    def insert_row!(db, account, status)
      row = Queries::Insert.call(db, account_id: account.id, status_id: status.id, now: Time.current.floor(6))
      return row if row

      entry = FavouriteEntry.new(account: account, status: status)
      entry.errors.add(:status_id, :taken)
      raise Mastodon::Persistence::RecordInvalid, entry
    end

    def announce_trend(status)
      Fasp::AnnounceTrendWorker.perform_async(status.id, 'favourite') if Mastodon::Feature.fasp_enabled?
    end

    def run(statement, **binds)
      Qsql.source.with(connection_owner: ApplicationRecord) { |connection| statement.call(connection, **binds) }
    end

    def validate_associations!(account, status)
      return if account&.persisted? && status&.persisted?

      entry = FavouriteEntry.new(account: account, status: status)
      entry.errors.add(:account, :required) unless account&.persisted?
      entry.errors.add(:status, :required) unless status&.persisted?
      raise Mastodon::Persistence::RecordInvalid, entry
    end

    def batches(statement, limit, sql_limit: limit, **binds)
      after_id = nil
      loop do
        rows = run(statement, **binds, after_id: after_id, has_after: !after_id.nil?, limit: sql_limit)
        break if rows.empty?

        yield rows
        break if rows.size < limit

        after_id = rows.last.id
      end
    end

    def update_index(status)
      StatusesIndex.update_index(status) if Chewy.enabled? && Chewy.strategy.current.name != :bypass
    end

    def change_counter(db, transaction, status, delta)
      return if status.marked_for_destruction? || status.destroyed?

      Queries::ChangeStat.call(db, status_id: status.id, delta:, local: status.local?, cap: StatusStat::MAX_UNTRUSTED_COUNT, now: Time.current.floor(6))
      status.reset_status_stat
      transaction.after_rollback { status.reset_status_stat }
    end
  end
end
