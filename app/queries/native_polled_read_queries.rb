# frozen_string_literal: true

module NativePolledReadQueries
  extend Qsql::Queries

  AccountById = one(<<~SQL)
    SELECT a.id, a.domain, a.requested_deletion_at, u.approved, u.confirmed_at
    FROM accounts a LEFT JOIN LATERAL (
      SELECT approved, confirmed_at FROM users WHERE account_id = a.id ORDER BY id LIMIT 1
    ) u ON a.domain IS NULL
    WHERE a.id = :id
  SQL

  AccountByHandle = one(<<~SQL)
    SELECT id, requested_deletion_at FROM accounts
    WHERE lower(username) = :username AND lower(domain) IS NOT DISTINCT FROM :domain::varchar
    ORDER BY id LIMIT 1
  SQL

  FollowRequests = value(<<~SQL)
    SELECT count(*) FROM (
      SELECT 1 FROM follow_requests r JOIN accounts a ON a.id = r.account_id
      WHERE r.target_account_id = :account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      LIMIT 40
    ) counted
  SQL
end
