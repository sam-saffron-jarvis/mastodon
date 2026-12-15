# frozen_string_literal: true

module NotificationInbox
  module Queries
    extend Qsql::Queries

    fragment :columns, <<~SQL
      id, account_id, created_at, updated_at, filtered,
      from_account_id, activity_id, activity_type, group_key, type
    SQL

    fragment :unread_eligible, <<~SQL
      SELECT n.id, n.group_key, n.type
      FROM notifications n
      JOIN accounts sender ON sender.id = n.from_account_id
      WHERE n.account_id = :account_id
        AND sender.suspended_at IS NULL AND sender.requested_deletion_at IS NULL
        AND (:marker::bigint IS NULL OR n.id > :marker)
        AND (:include_filtered::boolean OR NOT n.filtered)
        AND (:sender_id::bigint IS NULL OR n.from_account_id = :sender_id)
        AND (:types::varchar[] IS NULL OR n.type = ANY(:types))
    SQL

    Unread = value <<~SQL
      WITH eligible AS NOT MATERIALIZED ({unread_eligible})
      SELECT count(*) FROM (SELECT id FROM eligible ORDER BY id LIMIT :limit) page
    SQL

    GroupedUnread = value <<~SQL
      WITH RECURSIVE eligible AS NOT MATERIALIZED ({unread_eligible}),
      keys AS NOT MATERIALIZED (
        SELECT id, COALESCE(CASE WHEN :grouped_types::varchar[] IS NULL OR type = ANY(:grouped_types) THEN group_key END,
                            'ungrouped-' || id) AS key
        FROM eligible
      ), page AS (
        (SELECT id, ARRAY[key] AS seen FROM keys ORDER BY id LIMIT 1)
        UNION ALL
        SELECT next.id, array_append(page.seen, next.key)
        FROM page CROSS JOIN LATERAL (
          SELECT id, key FROM keys WHERE id > page.id AND key <> ALL(page.seen) ORDER BY id LIMIT 1
        ) next WHERE cardinality(page.seen) < :limit::integer
      )
      SELECT count(*) FROM page
    SQL

    OwnedNotification = one <<~SQL
      SELECT {columns}
      FROM notifications
      WHERE account_id = :account_id AND id = :id
    SQL

    OwnedGroup = many <<~SQL
      SELECT {columns}
      FROM notifications
      WHERE account_id = :account_id AND group_key = :group_key
    SQL
  end
end
