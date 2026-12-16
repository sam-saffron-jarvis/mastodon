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

  FindByUnconfirmedEmail = one <<~SQL
    SELECT {user_json} FROM users u WHERE lower(u.unconfirmed_email) = lower(:email) LIMIT 1
  SQL

  FindForLdapUsername = one <<~SQL
    SELECT {user_json} FROM users u JOIN accounts a ON a.id = u.account_id
    WHERE lower(a.username) = lower(:username) LIMIT 1
  SQL

  FindForPamUsername = one <<~SQL
    SELECT {user_json} FROM users u JOIN accounts a ON a.id = u.account_id
    WHERE a.username = :username LIMIT 1
  SQL

  Latest = one 'SELECT {user_json} FROM users u ORDER BY u.id DESC LIMIT 1'
  Exists = value 'SELECT 1 AS one FROM users WHERE id = :id LIMIT 1'
  PendingRegistrationCount = value 'SELECT count(*) FROM users WHERE approved = FALSE'

  RegistrationCountBetween = value <<~SQL
    SELECT count(*) FROM users WHERE created_at >= :from AND created_at <= :through
  SQL

  AssignedUserCounts = many(<<~SQL).index_by(:role_id).skip_if_empty(:role_ids)
    SELECT role_id, count(*) AS user_count FROM users WHERE role_id = ANY(:role_ids::bigint[])
    GROUP BY role_id
  SQL

  PendingRegistrationBatch = many <<~SQL
    SELECT u.id, {user_json} FROM users u
    WHERE u.approved = FALSE AND (:after_id::bigint IS NULL OR u.id > :after_id)
    ORDER BY u.id LIMIT :limit
  SQL

  OldestPendingRegistrations = many <<~SQL
    SELECT u.id, {user_json} FROM users u WHERE u.approved = FALSE
    ORDER BY u.created_at, u.id LIMIT :limit
  SQL

  PendingRegistrationNotices = many <<~SQL
    SELECT u.id, u.account_id FROM users u
    WHERE u.approved = FALSE AND u.confirmation_sent_at IS NULL AND (:after_id::bigint IS NULL OR u.id > :after_id)
    ORDER BY u.id LIMIT :limit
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

  LockForAccountSecurity = one 'SELECT id FROM users WHERE id = :id FOR NO KEY UPDATE'

  InactiveSignupIpBatch = many <<~SQL
    SELECT id FROM users
    WHERE id <= :max_id AND sign_up_ip IS NOT NULL AND current_sign_in_at < :cutoff
    ORDER BY id DESC LIMIT 1000
  SQL

  EraseInactiveSignupIps = exec <<~SQL
    UPDATE users SET sign_up_ip = NULL, updated_at = GREATEST(updated_at, :erased_at::timestamp)
    WHERE id = ANY(:ids::bigint[]) AND sign_up_ip IS NOT NULL AND current_sign_in_at < :cutoff
  SQL

  LockExpiredRegistrations = many <<~SQL.squish
    SELECT u.id, u.account_id FROM users u JOIN accounts a ON a.id = u.account_id
    WHERE u.confirmed_at IS NULL AND u.confirmation_sent_at <= :cutoff
      AND (:after_id::bigint IS NULL OR u.id > :after_id)
      AND NOT EXISTS (SELECT 1 FROM users other WHERE other.account_id = u.account_id AND other.id <> u.id)
    ORDER BY u.id ASC LIMIT :limit FOR UPDATE OF u, a
  SQL

  RegistrationOwnerCounts = many <<~SQL.squish
    SELECT account_id, count(*) AS owner_count FROM users
    WHERE account_id = ANY(:account_ids::bigint[]) GROUP BY account_id
  SQL

  Count = value 'SELECT count(*) FROM users'

  InsertColumns = %w(
    account_id age_verified_at approved chosen_languages confirmation_sent_at
    confirmation_token confirmed_at consumed_timestep created_at created_by_application_id
    current_sign_in_at disabled email encrypted_password invite_id last_emailed_at
    last_sign_in_at locale otp_backup_codes otp_required_for_login otp_secret
    require_tos_interstitial reset_password_sent_at reset_password_token role_id settings
    sign_in_count sign_in_token sign_in_token_sent_at sign_up_ip time_zone
    unconfirmed_email updated_at webauthn_id
  ).freeze

  InsertValues = InsertColumns.map do |column|
    case column
    when 'chosen_languages', 'otp_backup_codes' then ":#{column}::varchar[]"
    else ":#{column}"
    end
  end.join(', ')

  Insert = one <<~SQL.squish
    INSERT INTO users (#{InsertColumns.join(', ')})
    VALUES (#{InsertValues})
    RETURNING id, created_at, updated_at
  SQL

  InsertWithId = one <<~SQL.squish
    INSERT INTO users (id, #{InsertColumns.join(', ')})
    VALUES (:id, #{InsertValues})
    RETURNING id, created_at, updated_at
  SQL

  UpdateAssignments = (InsertColumns - ['created_at']).map do |column|
    bind = case column
           when 'chosen_languages', 'otp_backup_codes' then ":#{column}::varchar[]"
           when 'sign_up_ip' then ':sign_up_ip::text::inet'
           else ":#{column}"
           end
    "#{column} = CASE WHEN '#{column}' = ANY(:changed::text[]) THEN #{bind} ELSE #{column} END"
  end.join(', ').freeze

  # Arbitrary profile changes must not restore stale roles, password hashes,
  # approval status or previously consumed OTP state from the hydrated row.
  UpdateAll = one <<~SQL.squish
    UPDATE users SET #{UpdateAssignments}
    WHERE id = :id AND (:expected_reset_token::text IS NULL OR reset_password_token = :expected_reset_token)
    RETURNING id, updated_at
  SQL

  ConsumeOtp = one <<~SQL.squish
    UPDATE users SET consumed_timestep = :consumed_timestep, updated_at = :updated_at
    WHERE id = :id AND updated_at IS NOT DISTINCT FROM :expected_updated_at
      AND otp_secret IS NOT DISTINCT FROM :expected_otp_secret
      AND (consumed_timestep IS NULL OR consumed_timestep < :consumed_timestep)
    RETURNING updated_at
  SQL

  ConsumeOtpBackupCode = one <<~SQL.squish
    UPDATE users SET otp_backup_codes = array_remove(otp_backup_codes, :backup_code_hash::varchar),
      updated_at = :updated_at
    WHERE id = :id AND updated_at IS NOT DISTINCT FROM :expected_updated_at
      AND :backup_code_hash::varchar = ANY(otp_backup_codes)
    RETURNING otp_backup_codes, updated_at
  SQL

  Delete = exec 'DELETE FROM users WHERE id = :id'
end
