# frozen_string_literal: true

# Every remaining statement against notification_permissions. The
# NotificationPermission ActiveRecord model is retired; this module is the
# only application-level SQL surface for the table.
module NotificationPermissionQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, from_account_id, created_at, updated_at'

  Find = one 'SELECT {columns} FROM notification_permissions WHERE id = :id LIMIT 1'

  Exists = value <<~SQL
    SELECT 1 AS present FROM notification_permissions
    WHERE TRUE /*account*/ /*from_account*/
    LIMIT 1
  SQL
  Exists.optional(:account, 'AND account_id = :account_id')
    .optional(:from_account, 'AND from_account_id = :from_account_id')
    .optional(:from_accounts, from_account: 'AND from_account_id = ANY(:from_account_ids::bigint[])')

  Rows = many <<~SQL
    SELECT {columns} FROM notification_permissions
    WHERE TRUE /*account*/ /*from_account*/
    ORDER BY id ASC
  SQL
  Rows.optional(:account, 'AND account_id = :account_id')
    .optional(:from_account, 'AND from_account_id = :from_account_id')
    .optional(:from_accounts, from_account: 'AND from_account_id = ANY(:from_account_ids::bigint[])')

  Delete = exec <<~SQL
    DELETE FROM notification_permissions
    WHERE TRUE /*account*/ /*from_account*/
  SQL
  Delete.optional(:account, 'AND account_id = :account_id')
    .optional(:from_account, 'AND from_account_id = :from_account_id')
    .optional(:from_accounts, from_account: 'AND from_account_id = ANY(:from_account_ids::bigint[])')

  Insert = one <<~SQL
    INSERT INTO notification_permissions (account_id, from_account_id, created_at, updated_at)
    VALUES (:account_id, :from_account_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE notification_permissions
    SET account_id = :account_id, from_account_id = :from_account_id, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  DeleteById = exec 'DELETE FROM notification_permissions WHERE id = :id'
end
