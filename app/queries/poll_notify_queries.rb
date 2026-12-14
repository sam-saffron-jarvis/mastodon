# frozen_string_literal: true

module PollNotifyQueries
  extend Qsql::Queries

  KeptStatusId = value 'SELECT id FROM statuses WHERE id = :id AND deleted_at IS NULL'

  FollowerInboxes = column <<~SQL.squish
    SELECT DISTINCT coalesce(nullif(a.shared_inbox_url, ''), a.inbox_url)
    FROM follows f
    INNER JOIN accounts a ON a.id = f.account_id
    WHERE f.target_account_id = :account_id
      AND a.protocol = 1
      AND a.requested_deletion_at IS NULL
      AND coalesce(nullif(a.shared_inbox_url, ''), a.inbox_url) <> ''
  SQL
end
