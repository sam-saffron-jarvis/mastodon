# frozen_string_literal: true

# Explicit SQL for notification_requests. NotificationRequest is a plain
# ActiveModel value; all scoping, pagination and writes are named statements.
module NotificationRequestQueries
  extend Qsql::Queries

  fragment :columns, 'id, notifications_count, created_at, updated_at, account_id, from_account_id, last_status_id'

  Find = one 'SELECT {columns} FROM notification_requests WHERE id = :id LIMIT 1'

  Exists = value 'SELECT 1 AS present FROM notification_requests WHERE id = :id LIMIT 1'

  Count = value 'SELECT count(*) FROM notification_requests'

  OwnedIds = column <<~SQL
    SELECT id FROM notification_requests
    WHERE account_id = :account_id /*before*/
    ORDER BY id DESC LIMIT :limit
  SQL
  OwnedIds.optional(:before, 'AND id < :before_id')

  Insert = one <<~SQL
    INSERT INTO notification_requests
      (notifications_count, created_at, updated_at, account_id, from_account_id, last_status_id)
    VALUES (:notifications_count, :created_at, :updated_at, :account_id, :from_account_id, :last_status_id)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE notification_requests
    SET notifications_count = :notifications_count,
        last_status_id = :last_status_id,
        updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM notification_requests WHERE id = :id'
end
