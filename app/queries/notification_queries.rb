# frozen_string_literal: true

# Explicit SQL for notifications. The Notification ActiveRecord model is
# retired; reads, scoped lists, grouped pages and writes issue these named
# statements through Qsql. Filter values are explicit nullable binds so each
# statement keeps one stable shape.
module NotificationQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    notifications.id, notifications.account_id, notifications.created_at,
    notifications.updated_at, notifications.filtered,
    notifications.from_account_id, notifications.activity_id,
    notifications.activity_type, notifications.group_key, notifications.type
  SQL

  fragment :filters, <<~SQL.squish
    (:account_id::bigint IS NULL OR notifications.account_id = :account_id::bigint)
    AND (:from_account_id::bigint IS NULL OR notifications.from_account_id = :from_account_id::bigint)
    AND (cardinality(:from_account_ids::bigint[]) = 0 OR notifications.from_account_id = ANY(:from_account_ids::bigint[]))
    AND (:id::bigint IS NULL OR notifications.id = :id::bigint)
    AND (cardinality(:ids::bigint[]) = 0 OR notifications.id = ANY(:ids::bigint[]))
    AND (:filtered::boolean IS NULL OR notifications.filtered = :filtered::boolean)
    AND (NOT :no_types::boolean)
    AND (cardinality(:types::varchar[]) = 0 OR notifications.type = ANY(:types::varchar[]))
    AND (:group_key::varchar IS NULL OR notifications.group_key = :group_key::varchar)
    AND (:activity_type::varchar IS NULL OR notifications.activity_type = :activity_type::varchar)
    AND (:activity_id::bigint IS NULL OR notifications.activity_id = :activity_id::bigint)
    AND (:max_id::bigint IS NULL OR notifications.id < :max_id::bigint)
    AND (:since_id::bigint IS NULL OR notifications.id > :since_id::bigint)
    AND (NOT :without_suspended::boolean OR EXISTS (
      SELECT 1 FROM accounts a
      WHERE a.id = notifications.from_account_id
        AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
    ))
  SQL

  Find = one 'SELECT {columns} FROM notifications WHERE id = :id LIMIT 1'

  ExistsById = value 'SELECT 1 AS present FROM notifications WHERE id = :id LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM notifications'

  RowsDesc = many <<~SQL
    SELECT {columns} FROM notifications
    WHERE {filters}
    ORDER BY notifications.id DESC
    LIMIT :limit OFFSET :offset
  SQL

  RowsAsc = many <<~SQL
    SELECT {columns} FROM notifications
    WHERE {filters}
    ORDER BY notifications.id ASC
    LIMIT :limit OFFSET :offset
  SQL

  fragment :grouped_where, <<~SQL.squish
    WITH candidates AS (
      SELECT notifications.*,
             COALESCE(
               CASE
                 WHEN cardinality(:grouped_types::varchar[]) > 0 THEN
                   CASE WHEN notifications.type = ANY(:grouped_types::varchar[]) THEN notifications.group_key ELSE NULL END
                 ELSE notifications.group_key
               END,
               'ungrouped-' || notifications.id
             ) AS page_group_key
      FROM notifications
      WHERE {filters}
    ), first_rows AS (
      SELECT DISTINCT ON (page_group_key) candidates.*
      FROM candidates
  SQL

  GroupsDesc = many <<~SQL
    {grouped_where}
      ORDER BY page_group_key, id DESC
    )
    SELECT id, account_id, created_at, updated_at, filtered, from_account_id, activity_id, activity_type, group_key, type
    FROM first_rows
    ORDER BY id DESC
    LIMIT :limit OFFSET :offset
  SQL

  GroupsAsc = many <<~SQL
    {grouped_where}
      ORDER BY page_group_key, id ASC
    )
    SELECT id, account_id, created_at, updated_at, filtered, from_account_id, activity_id, activity_type, group_key, type
    FROM first_rows
    ORDER BY id ASC
    LIMIT :limit OFFSET :offset
  SQL

  Insert = one <<~SQL
    INSERT INTO notifications
      (account_id, from_account_id, activity_type, activity_id, type, filtered, group_key, created_at, updated_at)
    VALUES
      (:account_id, :from_account_id, :activity_type, :activity_id, :type, :filtered, :group_key, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE notifications
    SET from_account_id = :from_account_id,
        activity_type = :activity_type,
        activity_id = :activity_id,
        type = :type,
        filtered = :filtered,
        group_key = :group_key,
        updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  UpdateType = one 'UPDATE notifications SET type = :type WHERE id = :id RETURNING type'

  Delete = exec 'DELETE FROM notifications WHERE id = :id'

  DeleteWhere = exec <<~SQL
    DELETE FROM notifications
    WHERE TRUE
      /*account_id*/
      /*from_account_id*/
      /*from_account_ids*/
      /*id*/
      /*ids*/
  SQL

  DeleteWhere.optional(:account_id, 'AND account_id = :account_id')
    .optional(:from_account_id, 'AND from_account_id = :from_account_id')
    .optional(:from_account_ids, 'AND from_account_id = ANY(:from_account_ids::bigint[])')
    .optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
end
