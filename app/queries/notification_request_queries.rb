# frozen_string_literal: true

# Explicit SQL for notification_requests. NotificationRequest is a plain
# ActiveModel value; all scoping, pagination and writes are named statements.
module NotificationRequestQueries
  extend Qsql::Queries

  fragment :columns, 'id, notifications_count, created_at, updated_at, account_id, from_account_id, last_status_id'

  Find = one 'SELECT {columns} FROM notification_requests WHERE id = :id LIMIT 1'

  Exists = value 'SELECT 1 AS present FROM notification_requests WHERE id = :id LIMIT 1'

  Count = value 'SELECT count(*) FROM notification_requests'

  OwnedBatch = many <<~SQL
    SELECT {columns} FROM notification_requests
    WHERE account_id = :account_id /*before*/
    ORDER BY id DESC LIMIT :limit
  SQL
  OwnedBatch.optional(:before, 'AND id < :before_id')

  SenderBatch = many <<~SQL
    SELECT {columns} FROM notification_requests
    WHERE from_account_id = :from_account_id /*before*/
    ORDER BY id DESC LIMIT :limit
  SQL
  SenderBatch.optional(:before, 'AND id < :before_id')

  Insert = one <<~SQL
    INSERT INTO notification_requests
      (notifications_count, created_at, updated_at, account_id, from_account_id, last_status_id)
    VALUES (:notifications_count, :created_at, :updated_at, :account_id, :from_account_id, :last_status_id)
    RETURNING {columns}
  SQL

  fragment :owned_request, 'id = :id AND account_id = :account_id AND from_account_id = :previous_sender_id'

  # Use the existing write grant for a lock-only read of the same request.
  # The caller counts in a separate statement after any wait for the lock.
  Update = one <<~SQL
    WITH locked AS (
      SELECT {columns} FROM notification_requests
      WHERE :lock_only::boolean AND {owned_request}
      FOR NO KEY UPDATE
    ), updated AS (
      UPDATE notification_requests
      SET notifications_count = :notifications_count,
          from_account_id = COALESCE(:new_sender_id::bigint, from_account_id),
          last_status_id = CASE WHEN :replace_last_status::boolean THEN :last_status_id::bigint ELSE last_status_id END,
          updated_at = :updated_at
      WHERE NOT :lock_only::boolean AND {owned_request}
      RETURNING {columns}
    )
    SELECT {columns} FROM locked
    UNION ALL
    SELECT {columns} FROM updated
  SQL

  Delete = exec <<~SQL
    DELETE FROM notification_requests
    WHERE id = :id AND account_id = :account_id AND from_account_id = :from_account_id
  SQL
end
