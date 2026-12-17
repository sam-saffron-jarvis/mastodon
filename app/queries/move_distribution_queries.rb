# frozen_string_literal: true

module MoveDistributionQueries
  extend Qsql::Queries

  FollowerInboxes = column <<~SQL
    SELECT DISTINCT coalesce(nullif(a.shared_inbox_url, ''), a.inbox_url)
    FROM follows f
    INNER JOIN accounts a ON a.id = f.account_id
    WHERE f.target_account_id = :account_id
      AND a.protocol = 1
      AND a.requested_deletion_at IS NULL
      AND coalesce(nullif(a.shared_inbox_url, ''), a.inbox_url) <> ''
  SQL

  BlockerInboxes = column <<~SQL
    SELECT DISTINCT coalesce(nullif(a.shared_inbox_url, ''), a.inbox_url)
    FROM blocks b
    INNER JOIN accounts a ON a.id = b.account_id
    WHERE b.target_account_id = :account_id
      AND a.protocol = 1
      AND a.requested_deletion_at IS NULL
      AND coalesce(nullif(a.shared_inbox_url, ''), a.inbox_url) <> ''
  SQL
end
