# frozen_string_literal: true

module UserRegistration::Queries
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
end
