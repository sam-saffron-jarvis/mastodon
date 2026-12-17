# frozen_string_literal: true

module UserSecurity::OtpEnrollment
  Enrollment = Data.define(:recovery_codes)

  def self.confirm(user, code, secret:)
    result = UserSecurity.with_lock(user.id) do
      owner = User.find(user.id)
      next unless user.otp_enrollment_snapshot_matches?(owner)
      next unless owner.validate_and_consume_otp!(code, otp_secret: secret)

      owner.otp_required_for_login = true
      owner.otp_secret = secret
      codes = UserSecurity::RecoveryCodes.prepare(owner) if owner.otp_backup_codes.blank?
      owner.save!
      [owner, codes]
    end
    return unless result

    owner, codes = result
    user.apply_saved_two_factor_settings(owner)
    UserMailer.two_factor_enabled(user).deliver_later!
    Enrollment.new(recovery_codes: codes)
  end

  def self.provisioning_uri(secret, account_name:, issuer:)
    ROTP::TOTP.new(secret, issuer:).provisioning_uri(account_name)
  end
end
