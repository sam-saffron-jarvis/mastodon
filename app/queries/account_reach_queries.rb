# frozen_string_literal: true

module AccountReachQueries
  extend Qsql::Queries

  fragment :inboxes, <<~SQL.squish
    SELECT DISTINCT COALESCE(NULLIF(a.shared_inbox_url, ''), a.inbox_url) AS inbox FROM accounts a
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
