# frozen_string_literal: true

module NotificationDelivery
  module Queries
    extend Qsql::Queries

    # FilteredNotificationCleanupWorker: delete all filtered notifications from
    # the given senders to one recipient.
    DeleteFilteredForSenders = exec <<~SQL
      DELETE FROM notifications
      WHERE account_id = :account_id
        AND from_account_id = ANY(:from_account_ids::bigint[])
        AND filtered = true
    SQL

    # UnfilterNotificationsWorker: preserve `update_all(filtered: false)` and its
    # unchanged updated_at column.
    UnfilterForSender = exec <<~SQL
      UPDATE notifications
      SET filtered = false
      WHERE account_id = :account_id
        AND from_account_id = :from_account_id
        AND filtered = true
    SQL

    # Select direct-mention occurrences in notification order, not status order.
    DirectMentionBatch = many <<~SQL
      SELECT n.id, m.status_id
      FROM notifications n
      JOIN mentions m ON m.id = n.activity_id
      JOIN statuses s ON s.id = m.status_id
      WHERE n.account_id = :account_id AND n.from_account_id = :from_account_id
        AND n.filtered AND n.type = 'mention'
        AND s.visibility = 3 AND s.deleted_at IS NULL
        /*before*/
      ORDER BY n.id DESC
      LIMIT :limit
    SQL
    DirectMentionBatch.optional(:before, 'AND n.id < :before_id')

    EmailStatusIds = column <<~SQL
      SELECT id
      FROM statuses
      WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
        AND deleted_at IS NULL AND visibility = 0 AND reblog_of_id IS NULL
        AND (NOT reply OR in_reply_to_account_id = account_id)
    SQL

    SimilarExists = value <<~SQL
      SELECT 1 AS present FROM notifications
      WHERE account_id = :account_id
        AND activity_type = :activity_type
        AND activity_id = :activity_id
        /*type*/
      LIMIT 1
    SQL
    SimilarExists.optional(:typed, type: 'AND type = :type')
      .optional(:untyped, type: 'AND type IS NULL')

    DeleteSimilar = exec <<~SQL
      DELETE FROM notifications
      WHERE account_id = :account_id
        AND activity_type = :activity_type
        AND activity_id = :activity_id
        /*type*/
    SQL
    DeleteSimilar.optional(:typed, type: 'AND type = :type')
      .optional(:untyped, type: 'AND type IS NULL')
  end
end
