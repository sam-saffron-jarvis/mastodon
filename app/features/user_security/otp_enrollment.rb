# frozen_string_literal: true

module UserSecurity::OtpEnrollment
  Enrollment = Data.define(:recovery_codes)

  def self.confirm(user, code, secret:)
    return unless user.validate_and_consume_otp!(code, otp_secret: secret)

    user.otp_required_for_login = true
    user.otp_secret = secret
    codes = UserSecurity::RecoveryCodes.prepare(user) if user.otp_backup_codes.blank?
    user.save!
    UserMailer.two_factor_enabled(user).deliver_later!
    Enrollment.new(recovery_codes: codes)
  end

  def self.provisioning_uri(secret, account_name:, issuer:)
    ROTP::TOTP.new(secret, issuer:).provisioning_uri(account_name)
  end
end
