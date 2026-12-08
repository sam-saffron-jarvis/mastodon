# frozen_string_literal: true

# Typed access to the `bookmarks` table. Bookmark used to be an ActiveRecord
# model; this repository keeps the same visibility, ownership, callback and
# Chewy effects without an AR class or association.
class BookmarkRepository
  Queries = BookmarkQueries
  TABLE = Arel::Table.new(:bookmarks)
  DEFAULT_BATCH_SIZE = 1000

  class << self
    def find(account_id:, status_id:)
      row = run(Queries::Find, account_id: bigint(account_id), status_id: bigint(status_id))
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
    def create_or_find!(account:, status:)
      validate_associations!(account, status)
      stored = find(account_id: account.id, status_id: status.id)
      return stored if stored

      original = status.reblog? ? status.reblog : status
      raise_record_invalid(account, nil, :status, :required) if original.nil?
      raise_record_invalid(account, original, :status_id, :taken) if original.id != status.id && exists?(account_id: account.id, status_id: original.id)
      raise_record_invalid(account, original, :status, :required) unless original.persisted?

      ApplicationRecord.transaction do
        row = run(Queries::Insert, account_id: account.id, status_id: original.id, now: Time.current)
        if row
          update_index(original)
          entry(row, account: account, status: original)
        else
          # A concurrent find_or_create_by! returns the already stored row.
          stored = run(Queries::Find, account_id: account.id, status_id: original.id)
          raise_record_invalid(account, original, :status_id, :taken) unless stored

          entry(stored, account: account, status: original)
        end
      end
    end

    def destroy(bookmark, account: nil, status: nil)
      ApplicationRecord.transaction do
        run(Queries::Delete, id: bigint(bookmark.id))
        status ||= bookmark.status
        update_index(status)
        invalidate_cleanup_info(bookmark, account, status)
      end
      bookmark
    end

    def destroy_for_status(status)
      each_status_batch(status.id) do |rows|
        rows.each { |row| destroy(row, status: status) }
      end
    end

    def destroy_for_account(account)
      each_account_batch(account.id) do |rows|
        rows.each { |row| destroy(row, account: account) }
      end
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

    # The bookmarks index fallback. Options use `max_id`, `since_id` and
    # `min_id` like `Paginable#to_a_paginated_by_id`.
    def page(account_id, limit, options)
      ascending = options[:min_id].present?
      lower = ascending ? options[:min_id] : options[:since_id]
      max = options[:max_id]
      rows = run(ascending ? Queries::PageUp : Queries::PageDown,
                 account_id: bigint(account_id), limit:,
                 max_id: cursor(max), has_max: max.present?,
                 lower_id: cursor(lower), has_lower: lower.present?)
      rows.reverse! if ascending
      entries = rows.map { |row| entry(row) }
      attach_statuses(entries)
      entries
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

      cursor = nil
      loop do
        rows = run(Queries::Batch, limit:, after_id: cursor, has_after: !cursor.nil?)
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

    def each_status_batch(status_id, limit: DEFAULT_BATCH_SIZE)
      cursor = nil
      loop do
        rows = run(Queries::StatusBatch, status_id: bigint(status_id), limit:,
                                         after_id: cursor, has_after: !cursor.nil?)
        break if rows.empty?

        yield rows.map { |row| entry(row) }
        break if rows.size < limit

        cursor = rows.last.id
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
      raise ActiveRecord::RecordInvalid, candidate if candidate.errors.any?
    end

    def raise_record_invalid(account, status, attribute, error)
      candidate = BookmarkEntry.new(account:, status:)
      candidate.errors.add(attribute, error)
      raise ActiveRecord::RecordInvalid, candidate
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
      Status.type_for_attribute('id').serialize(value)
    end
  end
end
