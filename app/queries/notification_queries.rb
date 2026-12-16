# frozen_string_literal: true

module NotificationQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    notifications.id, notifications.account_id, notifications.created_at,
    notifications.updated_at, notifications.filtered,
    notifications.from_account_id, notifications.activity_id,
    notifications.activity_type, notifications.group_key, notifications.type
  SQL

  Find = one 'SELECT {columns} FROM notifications WHERE id = :id LIMIT 1'

  ExistsById = value 'SELECT 1 AS present FROM notifications WHERE id = :id LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM notifications'

  LatestForActivity = one <<~SQL
    SELECT {columns} FROM notifications
    WHERE activity_type = :activity_type AND activity_id = :activity_id
    ORDER BY id DESC LIMIT 1
  SQL

  LatestQuote = one <<~SQL
    SELECT {columns} FROM notifications WHERE type = 'quote'
    ORDER BY created_at DESC, id DESC LIMIT 1
  SQL

  ActivityBatch = many <<~SQL
    SELECT id, account_id FROM notifications
    WHERE activity_type = :activity_type AND activity_id = :activity_id /*before*/
    ORDER BY id DESC LIMIT :limit
  SQL
  ActivityBatch.optional(:before, 'AND id < :before_id')

  RecipientBatch = many <<~SQL
    SELECT id, account_id FROM notifications WHERE account_id = :account_id /*before*/
    ORDER BY id DESC LIMIT :limit
  SQL
  RecipientBatch.optional(:before, 'AND id < :before_id')

  SenderBatch = many <<~SQL
    SELECT {columns} FROM notifications WHERE from_account_id = :from_account_id /*before*/
    ORDER BY id DESC LIMIT :limit
  SQL
  SenderBatch.optional(:before, 'AND id < :before_id')

  Insert = one <<~SQL
    INSERT INTO notifications
      (account_id, from_account_id, activity_type, activity_id, type, filtered, group_key, created_at, updated_at)
    VALUES
      (:account_id, :from_account_id, :activity_type, :activity_id, :type, :filtered, :group_key, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  # Keep the existing write grant, but never copy delivery fields from the
  # sender-transfer snapshot: the notification may have been unfiltered.
  Update = one <<~SQL
    UPDATE notifications
    SET from_account_id = :from_account_id, updated_at = :updated_at
    WHERE id = :id AND from_account_id = :previous_sender_id
    RETURNING {columns}
  SQL

  Delete = one <<~SQL
    DELETE FROM notifications WHERE id = :id AND account_id = :account_id
    RETURNING from_account_id
  SQL

  # Keep these write labels stable. Every granted variant requires the owner.
  DeleteWhere = exec <<~SQL
    DELETE FROM notifications WHERE (FALSE /*account_id*/) /*sender*/
  SQL
  DeleteWhere.optional(:account_id, 'OR account_id = :account_id')
             .optional(:from_account_id, sender: 'AND from_account_id = :from_account_id')
             .optional(:from_account_ids, sender: 'AND from_account_id = ANY(:from_account_ids::bigint[])')
end
