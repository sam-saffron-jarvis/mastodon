# frozen_string_literal: true

module AccountReachQueries
  extend Qsql::Queries

  fragment :inboxes, <<~SQL.squish
    SELECT DISTINCT COALESCE(NULLIF(a.shared_inbox_url, ''), a.inbox_url) AS inbox FROM accounts a
  SQL

  InteractionInboxes = column <<~SQL
    {inboxes}
    WHERE a.protocol = 1 AND a.id = ANY(:ids::bigint[]) /*safe*/
  SQL
  InteractionInboxes.optional(:safe, 'AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL')

  FollowerInboxes = column <<~SQL
    {inboxes} JOIN follows f ON a.id = f.account_id
    WHERE a.protocol = 1 AND a.requested_deletion_at IS NULL /*safe*/
      AND (f.target_account_id = :account_id /*thread*/)
  SQL
  FollowerInboxes.optional(:safe, 'AND a.suspended_at IS NULL')
                 .optional(:thread, <<~SQL.squish)
                   OR (f.target_account_id = :thread_account_id AND (a.domain IS NULL OR a.domain <> ALL(:excluded_domains::varchar[])))
                 SQL

  Reporters = many <<~SQL
    SELECT a.inbox_url, a.shared_inbox_url FROM accounts a
    WHERE a.protocol = 1 AND EXISTS (
      SELECT 1 FROM reports WHERE target_account_id = :account_id AND account_id = a.id
    ) ORDER BY a.id ASC
  SQL

  Mentioned = column <<~SQL
    {inboxes}
    JOIN mentions m ON m.account_id = a.id
    WHERE a.protocol = 1 AND m.status_id IN (
      SELECT id FROM statuses
      WHERE account_id = :account_id AND deleted_at IS NULL AND id >= :oldest_id
      ORDER BY id DESC LIMIT :status_limit
    )
  SQL

  Followed = column <<~SQL
    {inboxes}
    JOIN follows f ON f.target_account_id = a.id
    WHERE a.protocol = 1 AND f.account_id = :account_id AND f.created_at >= :since
  SQL

  Requested = column <<~SQL
    {inboxes}
    JOIN follow_requests r ON r.target_account_id = a.id
    WHERE a.protocol = 1 AND r.account_id = :account_id AND r.created_at >= :since
  SQL
end
