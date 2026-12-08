# frozen_string_literal: true

module NativeNotificationPolicyQueries
  extend Qsql::Queries

  Policy = one(<<~SQL)
    SELECT to_jsonb(p) AS attributes
    FROM notification_policies p
    WHERE p.account_id = :account_id
  SQL

  # Stock applies LIMIT to the single aggregate row, not to the input requests.
  Summary = one(<<~SQL)
    SELECT count(*) AS pending_requests_count,
           coalesce(sum(r.notifications_count), 0)::bigint AS pending_notifications_count
    FROM notification_requests r
    JOIN accounts a ON a.id = r.from_account_id
    WHERE r.account_id = :account_id
      AND a.requested_deletion_at IS NULL
      AND a.suspended_at IS NULL
  SQL
end
