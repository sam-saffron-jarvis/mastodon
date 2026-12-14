# frozen_string_literal: true

# Typed access to the `bookmarks` table. Bookmark used to be an ActiveRecord
# model; this repository keeps the same visibility, ownership, callback and
# Chewy effects without an AR class or association.
class BookmarkRepository
  Queries = BookmarkQueries
  TABLE = Arel::Table.new(:bookmarks) if defined?(Arel::Table)
  DEFAULT_BATCH_SIZE = 1000

  class << self
    def find(account_id:, status_id:, db: nil)
      binds = { account_id: bigint(account_id), status_id: bigint(status_id) }
      row = db ? Queries::Find.call(db, **binds) : run(Queries::Find, **binds)
      entry(row) if row
    end

    def find_entry(id)
      row = run(Queries::ById, id: bigint(id))
      entry(row) if row
    end

    def exists?(account_id:, status_id:)
      run(Queries::Exists, account_id: bigint(account_id), status_id: bigint(status_id))
    end

    # Mirrors `account.bookmarks.find_or_create_by!(account: account, status:
    # status)`: the raw store-first hit wins, a boost is normalised before its
    # insert, and a normalised duplicate raises the same uniqueness error.
    def create_or_find!(account:, status:, standalone: false)
      validate_associations!(account, status)
      return create_or_find_standalone!(account, status) if standalone

      stored = find(account_id: account.id, status_id: status.id)
      return stored if stored

      original = original_status!(account, status)
      outer_transaction = ApplicationRecord.current_transaction.open?
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, _transaction|
        insert!(db, account, original) { update_index(original) }
      end
    rescue PG::UniqueViolation, Mastodon::Persistence::RecordNotUnique
      raise if standalone # The standalone path certifies its own rollback.

      # Rails retries by the raw relation attributes, not the normalized key.
      row = run(outer_transaction ? Queries::LockedFind : Queries::Find, account_id: account.id, status_id: status.id)
      concurrent_entry!(row, account, status)
    end

    def destroy(bookmark, account: nil, status: nil, standalone: false)
      return bookmark if standalone && destroy_standalone(bookmark, status)

      ApplicationRecord.transaction do
        run(Queries::Delete, id: bigint(bookmark.id))
        status ||= bookmark.status
        update_index(status)
        invalidate_cleanup_info(bookmark, account, status)
      end
      bookmark
    end

    def destroy_for_status(status)
      run(Queries::ForStatus, status_id: status.id).each do |row|
        if row.account_id == status.account_id
          destroy_self_bookmark_for_status(row.id, status)
        else
          destroy(entry(row), status:)
        end
      end
    end

    def destroy_for_account(account)
      run(Queries::ForAccount, account_id: account.id).each { |row| destroy(entry(row), account:) }
    end

    def status_ids(account_id, status_ids)
      ids = Array(status_ids).filter_map { |status_id| bigint(status_id) }.uniq
      return [] if ids.empty?

      run(Queries::StatusIds, account_id: bigint(account_id), status_ids: ids).map(&:status_id)
    end

    def local_account_ids(status_id)
      run(Queries::LocalAccountIds, status_id: bigint(status_id)).map(&:account_id)
    end

    def count_for_account(account_id)
      run(Queries::CountForAccount, account_id: bigint(account_id))
    end

    # The bookmarks index. Options use `max_id`, `since_id` and
    # `min_id` like `Paginable#to_a_paginated_by_id`.
    def page(account_id, limit, options)
      ascending = options[:min_id].present?
      lower = ascending ? options[:min_id] : options[:since_id]
      max = options[:max_id]
      account_id = bigint(account_id)
      rows = page_rows(ascending ? Queries::PageUp : Queries::PageDown, account_id, limit, max, lower)
      rows.reverse! if ascending
      rows.map do |row|
        BookmarkEntry.new(id: row.bookmark_id, account_id: account_id, status: Qsql::Rails.instantiate(Status, row),
                          created_at: row.bookmark_created_at, updated_at: row.bookmark_updated_at)
      end
    end

    # Match the stock export's whole collection and separate Status preload,
    # dropping discarded rows and preserving descending bookmark order.
    def each_export_status(account_id)
      return enum_for(:each_export_status, account_id) unless block_given?

      ids = run(Queries::ExportStatusIds, account_id: bigint(account_id))
      return if ids.empty?

      statuses = Status.where(id: ids).index_by(&:id)
      ids.each do |id|
        status = statuses[id]
        yield status if status
      end
    end

    def each_account_batch(account_id, limit: DEFAULT_BATCH_SIZE, descending: false, with_statuses: false)
      return enum_for(:each_account_batch, account_id, limit:, descending:, with_statuses:) unless block_given?

      cursor = nil
      loop do
        rows = if descending
                 run(Queries::AccountBatchDown, account_id: bigint(account_id), limit:,
                                                before_id: cursor, has_before: !cursor.nil?)
               else
                 run(Queries::AccountBatchUp, account_id: bigint(account_id), limit:,
                                              after_id: cursor, has_after: !cursor.nil?)
               end
        break if rows.empty?

        entries = rows.map { |row| entry(row) }
        attach_statuses(entries) if with_statuses
        yield entries
        break if rows.size < limit

        cursor = rows.last.id
      end
    end

    # The statuses-index importer reads every bookmark row, so this is an
    # all-row batch rather than an account batch.
    def each_local_batch(limit: DEFAULT_BATCH_SIZE)
      return enum_for(:each_local_batch, limit:) unless block_given?

      sql_limit = limit.is_a?(Float) ? limit.to_i : limit
      cursor = nil
      loop do
        rows = run(Queries::Batch, limit: sql_limit, after_id: cursor, has_after: !cursor.nil?)
        break if rows.empty?

        yield rows.map { |row| entry(row) }
        break if rows.size < limit

        cursor = rows.last.id
      end
    end

    def purge_batch(account_id, ids)
      run(Queries::Purge, account_id: bigint(account_id), ids: ids.map { |id| bigint(id) })
    end

    private

    def destroy_standalone(bookmark, status)
      # The stock transaction owns Chewy and the self-bookmark cleanup callback.
      return false unless status.instance_of?(Status) && status.id == bookmark.status_id && status.account_id != bookmark.account_id && !Chewy.enabled?
      return false unless HomeTimelineDatabase.unbookmark_writer_available?

      id = bigint(bookmark.id)
      HomeTimelineDatabase.with_unbookmark_writer do |db|
        next false if db.pg.finished? || db.pg.status != PG::CONNECTION_OK
        next false unless db.pg.transaction_status == PG::PQTRANS_IDLE && db.pg.pipeline_status == PG::PQ_PIPELINE_OFF

        # Match the Rails-owned write's invalidation, and delete only the row
        # selected before the status read, even if it has since been replaced.
        ActiveRecord::Base.clear_query_caches_for_current_thread if ApplicationRecord.connection_pool.dirties_query_cache
        # Do not rescue and replay once the direct transaction is attempted.
        db.transaction { Queries::Delete.call(db, id:) }
        true
      end
    end

    def create_or_find_standalone!(account, status)
      raise ArgumentError, 'unsupported standalone bookmark' if status.reblog? || Chewy.enabled? || Mastodon::Feature.fasp_enabled?

      HomeTimelineDatabase.with_bookmark_creation_writer do |db|
        account_id = bigint(account.id)
        status_id = bigint(status.id)
        stored = Queries::Find.call(db, account_id:, status_id:)
        next entry(stored) if stored

        original = original_status!(account, status)
        insert_standalone!(db, account, original, account_id, status_id)
      end
    end

    def insert_standalone!(db, account, status, account_id, status_id)
      unique_error = nil
      db.transaction do
        insert!(db, account, status, standalone: true)
      rescue PG::UniqueViolation, Mastodon::Persistence::StatementInvalid => e
        if db.pg.transaction_status == PG::PQTRANS_INERROR
          error = e.is_a?(PG::UniqueViolation) ? e : e.cause
          unique_error = error if error.is_a?(PG::UniqueViolation)
        end
        raise
      end
    rescue PG::UniqueViolation, Mastodon::Persistence::StatementInvalid => e
      # The source can translate a statement or transaction failure. Only
      # recover the same PG statement error after a confirmed rollback, never
      # a failure at COMMIT or an unknown outcome on a lost connection.
      error = e.is_a?(PG::UniqueViolation) ? e : e.cause
      pg = db.pg
      raise unless unique_error && error.equal?(unique_error) && !pg.finished? && pg.status == PG::CONNECTION_OK && pg.transaction_status == PG::PQTRANS_IDLE && pg.pipeline_status == PG::PQ_PIPELINE_OFF

      concurrent_entry!(Queries::Find.call(db, account_id:, status_id:), account, status)
    end

    def original_status!(account, status)
      original = status.reblog? ? status.reblog : status
      raise_record_invalid(account, original, :status, :required) unless original&.persisted?
      original
    end

    def insert!(db, account, status, standalone: false)
      raise_record_invalid(account, status, :status_id, :taken) if Queries::Exists.call(db, account_id: account.id, status_id: status.id)

      ActiveRecord::Base.clear_query_caches_for_current_thread if standalone && ApplicationRecord.connection_pool.dirties_query_cache
      row = Queries::Insert.call(db, account_id: account.id, status_id: status.id, now: Time.current.floor(6))
      yield if block_given?
      entry(row, account:, status:)
    end

    def concurrent_entry!(row, account, status)
      raise Mastodon::Persistence::RecordNotFound.new('Could not find the concurrently inserted bookmark', 'Bookmark') unless row

      entry(row, account:, status:)
    end

    def page_rows(query, account_id, limit, max, lower)
      # Preserve the existing bigint serialization order and keep a present
      # cursor serialized to nil as a NULL comparison, not an absent bound.
      max_id = cursor(max)
      lower_id = cursor(lower)

      if max.present? && lower.present?
        run(query.variant(:after, :before), account_id:, limit:, max_id:, lower_id:)
      elsif max.present?
        run(query.variant(:before), account_id:, limit:, max_id:)
      elsif lower.present?
        run(query.variant(:after), account_id:, limit:, lower_id:)
      else
        run(query, account_id:, limit:)
      end
    end

    def destroy_self_bookmark_for_status(id, status)
      ApplicationRecord.transaction do
        policy = run(Queries::DeleteWithLocalCleanupPolicy, id:, account_id: status.account_id)
        update_index(status)
        Qsql::Rails.instantiate(AccountStatusesCleanupPolicy, policy).invalidate_last_inspected(status, :unbookmark) if policy
      end
    end

    def entry(row, account: nil, status: nil)
      BookmarkEntry.new(row, account:, status:)
    end

    def attach_statuses(entries)
      return if entries.empty?

      statuses = Status.where(id: entries.map(&:status_id)).index_by(&:id)
      entries.each { |bookmark| bookmark.status = statuses[bookmark.status_id] }
    end

    def validate_associations!(account, status)
      candidate = BookmarkEntry.new(account:, status:)
      candidate.errors.add(:account, :required) unless account&.persisted?
      candidate.errors.add(:status, :required) unless status&.persisted?
      raise Mastodon::Persistence::RecordInvalid, candidate if candidate.errors.any?
    end

    def raise_record_invalid(account, status, attribute, error)
      candidate = BookmarkEntry.new(account:, status:)
      candidate.errors.add(attribute, error)
      raise Mastodon::Persistence::RecordInvalid, candidate
    end

    # Mirrors Bookmark#invalidate_cleanup_info without loading the account
    # unless the bookmark belongs to the status author.
    def invalidate_cleanup_info(bookmark, account, status)
      return unless status&.account_id == bookmark.account_id

      account ||= bookmark.account
      return unless account&.local?

      account.statuses_cleanup_policy&.invalidate_last_inspected(status, :unbookmark)
    end

    # Mirrors the model's `update_index('statuses', :status)` callback.
    def update_index(status)
      StatusesIndex.update_index(status) if Chewy.enabled? && Chewy.strategy.current.name != :bypass
    end

    def run(statement, **binds)
      Qsql.source.with(connection_owner: ApplicationRecord) { |db| statement.call(db, **binds) }
    end

    def bigint(value)
      value = value.id if value.is_a?(ApplicationRecord)
      cursor(value)
    rescue ActiveModel::RangeError
      nil
    end

    def cursor(value)
      StatusGraph::Record::ID_TYPE.serialize(value)
    end
  end
end
