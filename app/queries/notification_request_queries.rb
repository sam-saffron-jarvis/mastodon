# frozen_string_literal: true

# Explicit SQL for notification_requests. NotificationRequest is a plain
# ActiveModel value; all scoping, pagination and writes are named statements.
module NotificationRequestQueries
  extend Qsql::Queries

  fragment :columns, 'id, notifications_count, created_at, updated_at, account_id, from_account_id, last_status_id'

  Find = one 'SELECT {columns} FROM notification_requests WHERE id = :id LIMIT 1'

  Exists = value 'SELECT 1 AS present FROM notification_requests WHERE id = :id LIMIT 1'

  RowsDesc = many <<~SQL
    SELECT nr.id, nr.notifications_count, nr.created_at, nr.updated_at,
           nr.account_id, nr.from_account_id, nr.last_status_id
    FROM notification_requests nr
    WHERE TRUE
      /*account_id*/
      /*from_account_id*/
      /*from_account_ids*/
      /*id*/
      /*ids*/
      /*max_id*/
      /*since_id*/
      /*without_suspended*/
    ORDER BY nr.id DESC
    LIMIT :limit OFFSET :offset
  SQL

  RowsDesc.optional(:account_id, 'AND nr.account_id = :account_id')
    .optional(:from_account_id, 'AND nr.from_account_id = :from_account_id')
    .optional(:from_account_ids, 'AND nr.from_account_id = ANY(:from_account_ids::bigint[])')
    .optional(:id, 'AND nr.id = :id')
    .optional(:ids, 'AND nr.id = ANY(:ids::bigint[])')
    .optional(:max_id, 'AND nr.id < :max_id')
    .optional(:since_id, 'AND nr.id > :since_id')
    .optional(:without_suspended, 'AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = nr.from_account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL)')

  RowsAsc = many <<~SQL
    SELECT nr.id, nr.notifications_count, nr.created_at, nr.updated_at,
           nr.account_id, nr.from_account_id, nr.last_status_id
    FROM notification_requests nr
    WHERE TRUE
      /*account_id*/
      /*from_account_id*/
      /*from_account_ids*/
      /*id*/
      /*ids*/
      /*max_id*/
      /*since_id*/
      /*without_suspended*/
    ORDER BY nr.id ASC
    LIMIT :limit OFFSET :offset
  SQL

  RowsAsc.optional(:account_id, 'AND nr.account_id = :account_id')
    .optional(:from_account_id, 'AND nr.from_account_id = :from_account_id')
    .optional(:from_account_ids, 'AND nr.from_account_id = ANY(:from_account_ids::bigint[])')
    .optional(:id, 'AND nr.id = :id')
    .optional(:ids, 'AND nr.id = ANY(:ids::bigint[])')
    .optional(:max_id, 'AND nr.id < :max_id')
    .optional(:since_id, 'AND nr.id > :since_id')
    .optional(:without_suspended, 'AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = nr.from_account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL)')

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

  DeleteWhere = exec <<~SQL
    DELETE FROM notification_requests nr
    WHERE TRUE
      /*account_id*/
      /*from_account_id*/
      /*from_account_ids*/
      /*id*/
      /*ids*/
  SQL

  DeleteWhere.optional(:account_id, 'AND nr.account_id = :account_id')
    .optional(:from_account_id, 'AND nr.from_account_id = :from_account_id')
    .optional(:from_account_ids, 'AND nr.from_account_id = ANY(:from_account_ids::bigint[])')
    .optional(:id, 'AND nr.id = :id')
    .optional(:ids, 'AND nr.id = ANY(:ids::bigint[])')
end
