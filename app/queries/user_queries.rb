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

  FindByAccountId = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.account_id = :account_id ORDER BY u.id ASC LIMIT 1
  SQL

  AdminAccountAccessDetails = many <<~SQL
    SELECT input.account_id, to_jsonb(u) AS user_attributes, to_jsonb(r) AS request_attributes,
           history.ip_attributes
    FROM unnest(:account_ids::bigint[]) AS input(account_id)
    LEFT JOIN LATERAL (
      SELECT * FROM users WHERE account_id = input.account_id ORDER BY id LIMIT 1
    ) u ON TRUE
    LEFT JOIN LATERAL (
      SELECT * FROM user_invite_requests WHERE user_id = u.id LIMIT 1
    ) r ON TRUE
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(to_jsonb(ip)) AS ip_attributes FROM user_ips ip WHERE ip.user_id = u.id
    ) history ON TRUE
  SQL

  FindByConfirmationToken = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.confirmation_token = :confirmation_token LIMIT 1
  SQL

  FindByResetPasswordToken = one <<~SQL.squish
    SELECT {user_json} FROM users u WHERE u.reset_password_token = :reset_password_token LIMIT 1
  SQL

  Collection = many <<~SQL.squish
    SELECT {user_json} FROM users u
    WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*email*/ /*email_prefix*/ /*account_id*/ /*account_ids*/ /*role_ids*/
      /*approved*/ /*pending*/ /*disabled*/ /*enabled*/ /*confirmed*/ /*unconfirmed*/
      /*confirmation_sent_null*/ /*confirmation_sent_at_before*/ /*confirmation_sent_at_through*/ /*confirmation_sent_at_from*/ /*confirmation_sent_at_eq*/ /*confirmation_token*/ /*reset_password_token*/ /*unconfirmed_email*/ /*signed_recently*/ /*not_signed_recently*/
      /*current_sign_in_lt*/ /*current_sign_in_lte*/ /*current_sign_in_gte*/ /*created_at_gt*/ /*created_at_gte*/ /*created_at_lt*/ /*created_at_lte*/
      /*account_available*/ /*except_ids*/ /*matches_ip*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND u.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND u.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:email, 'AND lower(u.email) = lower(:email)')
    .optional(:email_prefix, 'AND lower(u.email) LIKE lower(:email_prefix) || \'%\'')
    .optional(:account_id, 'AND u.account_id = :account_id')
    .optional(:account_ids, 'AND u.account_id = ANY(:account_ids::bigint[])')
    .optional(:role_ids, 'AND u.role_id = ANY(:role_ids::bigint[])')
    .optional(:approved, 'AND u.approved = :approved')
    .optional(:pending, 'AND u.approved = FALSE')
    .optional(:disabled, 'AND u.disabled = TRUE')
    .optional(:enabled, 'AND u.disabled = FALSE')
    .optional(:confirmed, 'AND u.confirmed_at IS NOT NULL')
    .optional(:unconfirmed, 'AND u.confirmed_at IS NULL')
    .optional(:confirmation_sent_null, 'AND u.confirmation_sent_at IS NULL')
    .optional(:confirmation_sent_at_before, 'AND u.confirmation_sent_at < :confirmation_before')
    .optional(:confirmation_sent_at_through, 'AND u.confirmation_sent_at <= :confirmation_before')
    .optional(:confirmation_sent_at_from, 'AND u.confirmation_sent_at >= :confirmation_from')
    .optional(:confirmation_sent_at_eq, 'AND u.confirmation_sent_at = :confirmation_sent_at')
    .optional(:confirmation_token, 'AND u.confirmation_token IS NOT DISTINCT FROM :confirmation_token')
    .optional(:reset_password_token, 'AND u.reset_password_token IS NOT DISTINCT FROM :reset_password_token')
    .optional(:unconfirmed_email, 'AND lower(u.unconfirmed_email) = lower(:unconfirmed_email)')
    .optional(:signed_recently, 'AND u.current_sign_in_at >= :signed_cutoff')
    .optional(:not_signed_recently, 'AND u.current_sign_in_at < :signed_cutoff')
    .optional(:current_sign_in_lt, 'AND u.current_sign_in_at < :before_time')
    .optional(:current_sign_in_lte, 'AND u.current_sign_in_at <= :before_time')
    .optional(:current_sign_in_gte, 'AND u.current_sign_in_at >= :after_time')
    .optional(:created_at_gt, 'AND u.created_at > :after_time')
    .optional(:created_at_gte, 'AND u.created_at >= :after_time')
    .optional(:created_at_lt, 'AND u.created_at < :before_time')
    .optional(:created_at_lte, 'AND u.created_at <= :before_time')
    .optional(:account_available, <<~SQL.squish)
      AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = u.account_id
                  AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL)
    SQL
    .optional(:except_ids, 'AND u.id <> ALL(:except_ids::bigint[])')
    .optional(:matches_ip, <<~SQL.squish)
      AND EXISTS (SELECT 1 FROM user_ips ui WHERE ui.user_id = u.id AND ui.ip << :cidr::inet)
    SQL
    .optional(:recent, order: 'ORDER BY u.id DESC')
    .optional(:id_ascending, order: 'ORDER BY u.id ASC')
    .optional(:oldest_first, order: 'ORDER BY u.created_at ASC, u.id ASC')
    .optional(:newest_first, order: 'ORDER BY u.created_at DESC, u.id DESC')
    .optional(:last_updated_first, order: 'ORDER BY u.updated_at DESC, u.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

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
  DeleteMany = exec 'DELETE FROM users WHERE id = ANY(:ids::bigint[])'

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
