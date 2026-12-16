# frozen_string_literal: true

module UserRegistration
  module Queries
    extend Qsql::Queries

    PendingRegistrationCount = value 'SELECT count(*) FROM users WHERE approved = FALSE'

    RegistrationCountBetween = value <<~SQL
      SELECT count(*) FROM users WHERE created_at >= :from AND created_at <= :through
    SQL

    PendingRegistrationBatch = many <<~SQL
      SELECT u.id, to_jsonb(u) AS user_attributes FROM users u
      WHERE u.approved = FALSE AND (:after_id::bigint IS NULL OR u.id > :after_id)
      ORDER BY u.id LIMIT :limit
    SQL

    OldestPendingRegistrations = many <<~SQL
      SELECT u.id, to_jsonb(u) AS user_attributes FROM users u WHERE u.approved = FALSE
      ORDER BY u.created_at, u.id LIMIT :limit
    SQL

    PendingRegistrationNotices = many <<~SQL
      SELECT u.id, u.account_id FROM users u
      WHERE u.approved = FALSE AND u.confirmation_sent_at IS NULL AND (:after_id::bigint IS NULL OR u.id > :after_id)
      ORDER BY u.id LIMIT :limit
    SQL

    InactiveSignupIpBatch = column <<~SQL
      SELECT id FROM users
      WHERE id <= :max_id AND sign_up_ip IS NOT NULL AND current_sign_in_at < :cutoff
      ORDER BY id DESC LIMIT 1000
    SQL

    EraseInactiveSignupIps = exec <<~SQL
      UPDATE users SET sign_up_ip = NULL, updated_at = GREATEST(updated_at, :erased_at::timestamp)
      WHERE id = ANY(:ids::bigint[]) AND sign_up_ip IS NOT NULL AND current_sign_in_at < :cutoff
    SQL

    LockExpiredRegistrations = many <<~SQL
      SELECT u.id, u.account_id FROM users u JOIN accounts a ON a.id = u.account_id
      WHERE u.confirmed_at IS NULL AND u.confirmation_sent_at <= :cutoff
        AND (:after_id::bigint IS NULL OR u.id > :after_id)
        AND NOT EXISTS (SELECT 1 FROM users other WHERE other.account_id = u.account_id AND other.id <> u.id)
      ORDER BY u.id ASC LIMIT :limit FOR UPDATE OF u, a
    SQL

    RegistrationOwnerCounts = many <<~SQL
      SELECT account_id, count(*) AS owner_count FROM users
      WHERE account_id = ANY(:account_ids::bigint[]) GROUP BY account_id
    SQL

    FindByUnconfirmedEmail = one <<~SQL
      SELECT to_jsonb(u) AS user_attributes FROM users u WHERE lower(u.unconfirmed_email) = lower(:email) LIMIT 1
    SQL

    FindForLdapUsername = one <<~SQL
      SELECT to_jsonb(u) AS user_attributes FROM users u JOIN accounts a ON a.id = u.account_id
      WHERE lower(a.username) = lower(:username) LIMIT 1
    SQL
  end
end
