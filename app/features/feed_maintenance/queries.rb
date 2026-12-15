# frozen_string_literal: true

module FeedMaintenance::Queries
  extend Qsql::Queries

  fragment :active_account, <<~SQL
    FROM accounts a JOIN users u ON u.account_id = a.id
    WHERE u.confirmed_at IS NOT NULL AND u.current_sign_in_at >= :cutoff
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
  SQL

  ActiveCount = value 'SELECT COUNT(*) {active_account}'

  ActivePage = many <<~SQL
    SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes {active_account}
    /*after*/ ORDER BY a.id LIMIT :limit
  SQL
  ActivePage.optional(:after, 'AND a.id > :after_id')

  KnownHomeFeedIds = column <<~SQL
    SELECT account_id FROM users
    WHERE account_id = ANY(:ids::bigint[]) AND confirmed_at IS NOT NULL AND current_sign_in_at >= :cutoff
  SQL
  KnownHomeFeedIds.skip_if_empty(:ids)
end
