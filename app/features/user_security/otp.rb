# frozen_string_literal: true

module UserSecurity::Otp
  class << self
    def consume(user_id, code, secret:, after_timestep:, drift:, expected_updated_at:, expected_otp_secret:)
      return if code.blank? || secret.blank?

      totp = ROTP::TOTP.new(secret)
      after = after_timestep && after_timestep * totp.interval
      timestamp = totp.verify(code.to_s.gsub(/\s+/, ''), drift_behind: drift, drift_ahead: drift, after: after)
      return unless timestamp

      write do |db|
        UserSecurity::Queries::ConsumeOtp.call(
          db, id: user_id, consumed_timestep: timestamp / totp.interval, updated_at: Time.current.floor(6),
          expected_updated_at:, expected_otp_secret:
        )
      end
    end

    def match_recovery_code(devise_model, hashes, code)
      return if code.blank?

      hashes.find do |hash|
        Devise::Encryptor.compare(devise_model, hash, code)
      rescue BCrypt::Errors::InvalidHash
        false
      end
    end

    def consume_recovery_code(user_id, hash, expected_updated_at:)
      write do |db|
        UserSecurity::Queries::ConsumeOtpBackupCode.call(
          db, id: user_id, backup_code_hash: hash, updated_at: Time.current.floor(6), expected_updated_at:
        )
      end
    end

    private

    def write(&block)
      Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
    end
  end
end
