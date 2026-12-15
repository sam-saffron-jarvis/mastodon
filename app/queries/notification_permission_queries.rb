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
    WHERE account_id = :account_id AND from_account_id = :from_account_id
    LIMIT 1
  SQL

  FromSender = many <<~SQL
    SELECT {columns} FROM notification_permissions
    WHERE account_id = :account_id AND from_account_id = :from_account_id /*after*/
    ORDER BY id LIMIT :limit
  SQL
  FromSender.optional(:after, 'AND id > :after_id')

  OwnedBatch = many <<~SQL
    SELECT {columns} FROM notification_permissions
    WHERE account_id = :account_id /*after*/
    ORDER BY id LIMIT :limit
  SQL
  OwnedBatch.optional(:after, 'AND id > :after_id')

  SentBy = many <<~SQL
    SELECT {columns} FROM notification_permissions
    WHERE from_account_id = :from_account_id /*after*/
    ORDER BY id LIMIT :limit
  SQL
  SentBy.optional(:after, 'AND id > :after_id')

  # Keep the existing write label; neither half matches without its scope.
  Delete = exec <<~SQL
    DELETE FROM notification_permissions
    WHERE (FALSE /*account*/) AND (FALSE /*from_account*/)
  SQL
  Delete.optional(:account, 'OR account_id = :account_id')
        .optional(:from_accounts, from_account: 'OR from_account_id = ANY(:from_account_ids::bigint[])')

  Insert = one <<~SQL
    INSERT INTO notification_permissions (account_id, from_account_id, created_at, updated_at)
    VALUES (:account_id, :from_account_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE notification_permissions
    SET from_account_id = :from_account_id, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  DeleteById = exec 'DELETE FROM notification_permissions WHERE id = :id'
end
