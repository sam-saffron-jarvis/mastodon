# frozen_string_literal: true

module UserSecurity
  module Queries
    extend Qsql::Queries

    LockUser = one <<~SQL
      SELECT id, current_sign_in_at, sign_in_count
      FROM users WHERE id = :id FOR NO KEY UPDATE
    SQL

    ConsumeOtp = one <<~SQL
      UPDATE users SET consumed_timestep = :consumed_timestep, updated_at = :updated_at
      WHERE id = :id AND updated_at IS NOT DISTINCT FROM :expected_updated_at
        AND otp_secret IS NOT DISTINCT FROM :expected_otp_secret
        AND (consumed_timestep IS NULL OR consumed_timestep < :consumed_timestep)
      RETURNING consumed_timestep, updated_at
    SQL

    ConsumeOtpBackupCode = one <<~SQL
      UPDATE users SET otp_backup_codes = array_remove(otp_backup_codes, :backup_code_hash::varchar),
        updated_at = :updated_at
      WHERE id = :id AND updated_at IS NOT DISTINCT FROM :expected_updated_at
        AND :backup_code_hash::varchar = ANY(otp_backup_codes)
      RETURNING otp_backup_codes, updated_at
    SQL

    ResetTokenExists = value <<~SQL
      SELECT 1 AS one FROM users WHERE reset_password_token = :token_digest LIMIT 1
    SQL
  end
end
