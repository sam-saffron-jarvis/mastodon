# frozen_string_literal: true

# Write-side maintenance statements for notification workers. Notification is
# still used by serializers and association owners in other lanes, so these
# paths issue explicit SQL instead of loading and mutating records.
module NotificationMaintenanceQueries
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

  # UnfilterNotificationsWorker: direct mention notifications whose status is
  # direct-visibility, in the sender/recipient pair.
  DirectMentionStatusIds = column <<~SQL
    SELECT m.status_id
    FROM notifications n
    INNER JOIN mentions m ON m.id = n.activity_id
    INNER JOIN statuses s ON s.id = m.status_id
    WHERE n.account_id = :account_id
      AND n.from_account_id = :from_account_id
      AND n.filtered = true
      AND n.type = 'mention'
      AND s.visibility = 3
    ORDER BY n.id ASC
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
