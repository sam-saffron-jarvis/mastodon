# frozen_string_literal: true

module Relationships
  module Requests
    module Queries
      extend Qsql::Queries

      # Request IDs, not account IDs, define the order and both cursor bounds.
      # The source account must be available before applying the limit. Carry
      # that account into hydration rather than looking it up a second time.
      # rubocop:disable-next Rails/SquishedSQLHeredocs -- Also loaded by qsql without Active Support.
      IncomingPage = many(<<~SQL)
        WITH page AS (
          SELECT r.id, r.account_id, to_jsonb(a) - 'private_key' AS account_attributes
          FROM follow_requests r JOIN accounts a ON a.id = r.account_id
          WHERE r.target_account_id = :viewer_id
            AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
            /*before*/ /*after*/
          ORDER BY r.id DESC LIMIT :limit
        )
        SELECT page.id, page.account_attributes, to_jsonb(s) AS stat_attributes,
               CASE WHEN u.id IS NOT NULL THEN jsonb_build_object(
                 'id', u.id, 'account_id', u.account_id, 'role_id', u.role_id, 'settings', u.settings
               ) END AS user_attributes
        FROM page
        LEFT JOIN account_stats s ON s.account_id = page.account_id
        LEFT JOIN LATERAL (SELECT id, account_id, role_id, settings FROM users WHERE account_id = page.account_id LIMIT 1) u ON TRUE
        ORDER BY page.id DESC
      SQL
      IncomingPage.optional(:before, before: 'AND r.id < :max_id').optional(:after, after: 'AND r.id > :since_id')
    end
  end
end
