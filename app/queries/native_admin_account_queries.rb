# frozen_string_literal: true

module NativeAdminAccountQueries
  extend Qsql::Queries

  # rubocop:disable-next Rails/SquishedSQLHeredocs -- The standalone qsql check does not load Active Support.
  Show = one(<<~SQL)
    SELECT to_jsonb(accounts) - 'private_key' AS account_attributes,
           to_jsonb(account_stats) AS stat_attributes,
           to_jsonb(users) AS user_attributes,
           to_jsonb(user_roles) AS role_attributes,
           to_jsonb(user_invite_requests) AS request_attributes
    FROM accounts
    LEFT JOIN account_stats ON account_stats.account_id = accounts.id
    LEFT JOIN LATERAL (SELECT id, account_id, role_id, email, confirmed_at, disabled, approved, locale, created_by_application_id, invite_id, settings
                       FROM users WHERE users.account_id = accounts.id LIMIT 1) AS users ON TRUE
    LEFT JOIN user_roles ON user_roles.id = users.role_id
    LEFT JOIN LATERAL (SELECT user_invite_requests.* FROM user_invite_requests WHERE user_invite_requests.user_id = users.id LIMIT 1) AS user_invite_requests ON TRUE
    WHERE accounts.id = :id
  SQL
end
