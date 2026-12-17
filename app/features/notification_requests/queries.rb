# frozen_string_literal: true

module NotificationRequests
  module Queries
    extend Qsql::Queries

    fragment :columns, <<~SQL
      r.id, r.notifications_count, r.created_at, r.updated_at,
      r.account_id, r.from_account_id, r.last_status_id
    SQL

    OwnedById = one <<~SQL
      SELECT {columns}
      FROM notification_requests r
      WHERE r.account_id = :account_id AND r.id = :id
    SQL

    BySender = one <<~SQL
      SELECT {columns}
      FROM notification_requests r
      WHERE r.account_id = :account_id AND r.from_account_id = :from_account_id
    SQL

    FilteredNotificationCount = value <<~SQL
      SELECT count(*) FROM (
        SELECT 1
        FROM notifications
        WHERE account_id = :account_id AND from_account_id = :from_account_id
          AND filtered AND type IN ('mention', 'quote')
        LIMIT :limit
      ) matching_notifications
    SQL

    OwnedSelection = many(<<~SQL).skip_if_empty(:ids)
      SELECT {columns}
      FROM notification_requests r
      WHERE r.account_id = :account_id AND r.id = ANY(:ids::bigint[])
    SQL

    Page = many <<~SQL
      SELECT {columns}
      FROM notification_requests r
      JOIN accounts sender ON sender.id = r.from_account_id
      WHERE r.account_id = :account_id
        AND sender.suspended_at IS NULL
        AND sender.requested_deletion_at IS NULL
        /*before*/
        /*after*/
      ORDER BY r.id /*order*/
      LIMIT :limit
    SQL

    Page.optional(:ascending, order: 'ASC')
        .optional(:descending, order: 'DESC')
        .optional(:before, 'AND r.id < :before_id')
        .optional(:after, 'AND r.id > :after_id')
  end
end
