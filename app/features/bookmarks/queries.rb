# frozen_string_literal: true

module Bookmarks
  module Queries
    extend Qsql::Queries

    fragment :columns, 'id, account_id, status_id, created_at, updated_at'

    Find = one <<~SQL
      SELECT {columns} FROM bookmarks
      WHERE account_id = :account_id AND status_id = :status_id
    SQL

    LockedFind = one <<~SQL
      SELECT {columns} FROM bookmarks
      WHERE account_id = :account_id AND status_id = :status_id FOR UPDATE
    SQL

    Exists = value <<~SQL
      SELECT EXISTS (SELECT 1 FROM bookmarks WHERE account_id = :account_id AND status_id = :status_id)
    SQL

    ById = one 'SELECT {columns} FROM bookmarks WHERE id = :id'

    # Let the savepoint see the unique error so the retry uses Rails' raw key.
    Insert = one <<~SQL
      INSERT INTO bookmarks (account_id, status_id, created_at, updated_at)
      VALUES (:account_id, :status_id, :now, :now)
      RETURNING {columns}
    SQL

    Delete = exec 'DELETE FROM bookmarks WHERE id = :id'

    # Return the policy that the self-bookmark after-destroy callback needs
    # without reloading the Account and policy after the qsql write clears AR's
    # query cache. The policy lookup is independent of whether the DELETE found
    # the row: stock destroy still ran the callbacks for a concurrently removed row.
    DeleteWithLocalCleanupPolicy = one <<~SQL
      WITH removed AS (DELETE FROM bookmarks WHERE id = :id)
      SELECT p.* FROM account_statuses_cleanup_policies p
      JOIN accounts a ON a.id = p.account_id AND a.domain IS NULL
      WHERE p.account_id = :account_id
      LIMIT 1
    SQL

    StatusIds = many <<~SQL
      SELECT status_id FROM bookmarks
      WHERE account_id = :account_id AND status_id = ANY(:status_ids::bigint[])
    SQL

    LocalAccountIds = many <<~SQL
      SELECT b.account_id FROM bookmarks b
      JOIN accounts a ON a.id = b.account_id
      WHERE b.status_id = :status_id AND a.domain IS NULL
    SQL

    CountForAccount = value 'SELECT COUNT(*) FROM bookmarks WHERE account_id = :account_id'

    # `find_each` batches by bookmark id. The export forces descending order.
    AccountBatchUp = many <<~SQL
      SELECT {columns} FROM bookmarks
      WHERE account_id = :account_id AND (NOT :has_after::boolean OR id > :after_id)
      ORDER BY id ASC LIMIT :limit
    SQL

    AccountBatchDown = many <<~SQL
      SELECT {columns} FROM bookmarks
      WHERE account_id = :account_id AND (NOT :has_before::boolean OR id < :before_id)
      ORDER BY id DESC LIMIT :limit
    SQL

    # The stock statuses-index importer reads every bookmark row, not only rows
    # owned by local accounts.
    Batch = many <<~SQL
      SELECT {columns} FROM bookmarks
      WHERE (NOT :has_after::boolean OR id > :after_id)
      ORDER BY id ASC LIMIT :limit
    SQL

    # Stock dependent destroy loads the whole association without an ORDER BY.
    # Do not impose PK order: it can reverse the observed Chewy callback order.
    ForStatus = many 'SELECT {columns} FROM bookmarks WHERE status_id = :status_id'
    ForAccount = many 'SELECT {columns} FROM bookmarks WHERE account_id = :account_id'

    # Keep the Status kept scope applied by the stock association join.
    fragment :page_join, <<~SQL
      FROM bookmarks b
      JOIN statuses s ON s.id = b.status_id AND s.deleted_at IS NULL
      WHERE b.account_id = :account_id
    SQL

    # The export scans its whole descending bookmark list before preloading
    # statuses, preserving the two read phases of the stock association.
    ExportStatusIds = column(<<~SQL).custom_plan
      SELECT status_id FROM bookmarks WHERE account_id = :account_id ORDER BY id DESC
    SQL

    fragment :page_projection, <<~SQL
      s.*, b.id AS bookmark_id, b.created_at AS bookmark_created_at, b.updated_at AS bookmark_updated_at
    SQL

    # Separate the predicate shapes so PostgreSQL can use cursor index bounds
    # even when the prepared statement gets a generic plan.
    PageDown = many(<<~SQL)
      SELECT {page_projection} {page_join} /*before*/ /*after*/
      ORDER BY b.id DESC LIMIT :limit
    SQL
    PageDown.optional(:before, 'AND b.id < :max_id').optional(:after, 'AND b.id > :lower_id')

    PageUp = many(<<~SQL)
      SELECT {page_projection} {page_join} /*before*/ /*after*/
      ORDER BY b.id ASC LIMIT :limit
    SQL
    PageUp.optional(:before, 'AND b.id < :max_id').optional(:after, 'AND b.id > :lower_id')

    Purge = exec <<~SQL
      DELETE FROM bookmarks WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
    SQL
  end
end
