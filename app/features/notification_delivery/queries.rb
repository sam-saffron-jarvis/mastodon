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

    MergeAccountsExist = value <<~SQL
      SELECT EXISTS (SELECT 1 FROM accounts WHERE id = :account_id)
         AND EXISTS (SELECT 1 FROM accounts WHERE id = :from_account_id) AS both_present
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

    LocalMentionBatch = many <<~SQL
      SELECT m.id, m.account_id
      FROM mentions m
      JOIN accounts a ON a.id = m.account_id
      WHERE m.status_id = :status_id AND NOT m.silent AND a.domain IS NULL
        /*after*/
      ORDER BY m.id ASC
      LIMIT :limit
    SQL
    LocalMentionBatch.optional(:after, 'AND m.id > :after_id')

    LocalFollowerBatch = many <<~SQL
      SELECT a.id
      FROM follows f
      JOIN accounts a ON a.id = f.account_id
      JOIN users u ON u.account_id = a.id
      WHERE f.target_account_id = :author_id AND a.domain IS NULL
        AND a.requested_deletion_at IS NULL AND u.current_sign_in_at >= :active_since
        /*after*/
      ORDER BY a.id ASC
      LIMIT :limit
    SQL
    LocalFollowerBatch.optional(:after, 'AND a.id > :after_id')

    # Feed access for limited/direct posts includes silent mentions, unlike
    # notification delivery, which must never alert a silent mention.
    MentionedLocalFollowerBatch = many <<~SQL
      SELECT m.id, m.account_id
      FROM mentions m
      JOIN accounts a ON a.id = m.account_id
      JOIN users u ON u.account_id = a.id
      JOIN follows f ON f.account_id = a.id AND f.target_account_id = :author_id
      WHERE m.status_id = :status_id AND a.domain IS NULL
        AND a.requested_deletion_at IS NULL AND u.current_sign_in_at >= :active_since
        /*after*/
      ORDER BY m.id ASC
      LIMIT :limit
    SQL
    MentionedLocalFollowerBatch.optional(:after, 'AND m.id > :after_id')

    LocalCollectionUpdateRecipients = column <<~SQL
      SELECT i.account_id FROM collection_items i
      JOIN accounts a ON a.id = i.account_id
      WHERE i.collection_id = :collection_id AND i.state = :accepted AND a.domain IS NULL
      ORDER BY i.position, i.id
    SQL

    EmailStatusIds = column <<~SQL
      SELECT id
      FROM statuses
      WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
        AND deleted_at IS NULL AND visibility = 0 AND reblog_of_id IS NULL
        AND (NOT reply OR in_reply_to_account_id = account_id)
    SQL

    # No row means the sender has an explicit allow. A row of NULLs means
    # there is no saved policy and the application's defaults apply.
    RecipientPolicy = one <<~SQL
      SELECT p.for_limited_accounts, p.for_not_following, p.for_not_followers,
             p.for_new_accounts, p.for_private_mentions, p.for_bots
      FROM (VALUES (:account_id::bigint)) AS recipient(id)
      LEFT JOIN notification_policies p ON p.account_id = recipient.id
      WHERE NOT EXISTS (
        SELECT 1 FROM notification_permissions allowed
        WHERE allowed.account_id = recipient.id AND allowed.from_account_id = :from_account_id
      )
    SQL

    QuotedUpdateSenderId = value 'SELECT quoted_account_id FROM quotes WHERE status_id = :status_id LIMIT 1'

    RepliesToPrivateMention = value <<~SQL
      WITH RECURSIVE ancestors(id, in_reply_to_id, mention_id, path, depth) AS (
          SELECT s.id, s.in_reply_to_id, m.id, ARRAY[s.id], 0
          FROM statuses s
          LEFT JOIN mentions m ON m.silent = FALSE AND m.account_id = :sender_id AND m.status_id = s.id
          WHERE s.id = :id
        UNION ALL
          SELECT s.id, s.in_reply_to_id, m.id, ancestors.path || s.id, ancestors.depth + 1
          FROM ancestors
          JOIN statuses s ON s.id = ancestors.in_reply_to_id
          LEFT JOIN mentions m ON m.silent = FALSE AND m.account_id = :sender_id AND m.status_id = s.id AND s.account_id = :recipient_id
          WHERE ancestors.mention_id IS NULL AND NOT s.id = ANY(path) AND ancestors.depth < :depth_limit
      )
      SELECT EXISTS (
        SELECT 1 FROM ancestors JOIN statuses s ON s.id = ancestors.id
        WHERE ancestors.mention_id IS NOT NULL AND s.account_id = :recipient_id AND s.visibility = 3
      )
    SQL

    SimilarExists = value <<~SQL
      SELECT EXISTS (
        SELECT 1 FROM notifications
        WHERE account_id = :account_id AND activity_type = :activity_type AND activity_id = :activity_id
          AND type IS NOT DISTINCT FROM :type::varchar
      )
    SQL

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
