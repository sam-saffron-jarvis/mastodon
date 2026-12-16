# frozen_string_literal: true

# Explicit SQL surface for users. The User ActiveRecord model is retired and
# User is a plain ActiveModel value object with Devise-compatible behaviour.
module UserQueries
  extend Qsql::Queries

  fragment :user_json, 'to_jsonb(u) AS user_attributes'

  Find = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.id = :id LIMIT 1
  SQL

  FindMany = many <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.id = ANY(:ids::bigint[])
  SQL

  FindByEmail = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE lower(u.email) = lower(:email) LIMIT 1
  SQL

  IdByEmail = value <<~SQL.squish
    SELECT u.id FROM users u WHERE lower(u.email) = lower(:email) LIMIT 1
  SQL

  FindByAccountId = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.account_id = :account_id ORDER BY u.id ASC LIMIT 1
  SQL

  AdminAccountAccessDetails = many <<~SQL
    SELECT input.account_id, to_jsonb(u) AS user_attributes, to_jsonb(r) AS request_attributes
    FROM unnest(:account_ids::bigint[]) AS input(account_id)
    LEFT JOIN LATERAL (
      SELECT * FROM users WHERE account_id = input.account_id ORDER BY id LIMIT 1
    ) u ON TRUE
    LEFT JOIN LATERAL (
      SELECT * FROM user_invite_requests WHERE user_id = u.id LIMIT 1
    ) r ON TRUE
  SQL

  FindByConfirmationToken = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.confirmation_token = :confirmation_token LIMIT 1
  SQL

  FindByResetPasswordToken = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.reset_password_token = :reset_password_token LIMIT 1
  SQL

  FindForPamUsername = one <<~SQL
    SELECT {user_json} FROM users u JOIN accounts a ON a.id = u.account_id
    WHERE a.username = :username LIMIT 1
  SQL

  Latest = one 'SELECT {user_json} FROM users u ORDER BY u.id DESC LIMIT 1'
  Exists = value 'SELECT 1 AS one FROM users WHERE id = :id LIMIT 1'
  AssignedUserCounts = many(<<~SQL).index_by(:role_id).skip_if_empty(:role_ids)
    SELECT role_id, count(*) AS user_count FROM users WHERE role_id = ANY(:role_ids::bigint[])
    GROUP BY role_id
  SQL

  fragment :users_with_roles_page, <<~SQL
    WHERE u.role_id = ANY(:role_ids::bigint[]) AND (:after_id::bigint IS NULL OR u.id > :after_id)
    ORDER BY u.id LIMIT :limit
  SQL

  UsersWithRolesBatch = many(<<~SQL).skip_if_empty(:role_ids)
    SELECT u.id, {user_json} FROM users u {users_with_roles_page}
  SQL

  UsersWithRolesAndAccountsBatch = many(<<~SQL).skip_if_empty(:role_ids)
    SELECT u.id, {user_json}, to_jsonb(a) - 'private_key' AS account_attributes
    FROM users u LEFT JOIN accounts a ON a.id = u.account_id
    {users_with_roles_page}
  SQL

  RecentlySignedInBatch = many <<~SQL
    SELECT u.id, {user_json}, to_jsonb(a) - 'private_key' AS account_attributes
    FROM users u LEFT JOIN accounts a ON a.id = u.account_id
    WHERE u.current_sign_in_at >= :cutoff AND (:after_id::bigint IS NULL OR u.id > :after_id)
    ORDER BY u.id LIMIT :limit
  SQL

  EarlierSignInsBatch = many <<~SQL
    SELECT u.id, {user_json} FROM users u
    WHERE u.current_sign_in_at < :cutoff AND (:after_id::bigint IS NULL OR u.id > :after_id)
    ORDER BY u.id LIMIT :limit
  SQL

  ByConfirmationBatch = many <<~SQL
    SELECT u.id, {user_json} FROM users u
    WHERE (u.confirmed_at IS NOT NULL) = :confirmed AND (:after_id::bigint IS NULL OR u.id > :after_id)
    ORDER BY u.id LIMIT :limit
  SQL

  Count = value 'SELECT count(*) FROM users'

  Delete = exec 'DELETE FROM users WHERE id = :id'
end
