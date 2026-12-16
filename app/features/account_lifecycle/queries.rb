# frozen_string_literal: true

module AccountLifecycle::Queries
  extend Qsql::Queries

  AvailabilityState = one <<~SQL
    SELECT requested_deletion_at, suspended_at, suspension_origin FROM accounts WHERE id = :id
  SQL

  DeleteStatusTrends = exec 'DELETE FROM status_trends WHERE account_id = :account_id'

  UnallowedDomainAccountIds = many <<~SQL
    SELECT id FROM accounts WHERE domain = :domain /*after*/
    ORDER BY id LIMIT :limit
  SQL
  UnallowedDomainAccountIds.optional(:after, 'AND id > :after_id')

  UnallowedDomainAccounts = many <<~SQL
    SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes
    FROM accounts a WHERE a.domain = :domain /*after*/
    ORDER BY a.id LIMIT :limit
  SQL
  UnallowedDomainAccounts.optional(:after, 'AND a.id > :after_id')

  SuspendUnallowedDomainAccounts = exec <<~SQL
    UPDATE accounts SET suspended_at = :now, updated_at = :now
    WHERE id = ANY(:ids::bigint[]) AND domain = :domain
  SQL
end
