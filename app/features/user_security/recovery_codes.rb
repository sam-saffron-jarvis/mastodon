# frozen_string_literal: true

module UserSecurity::RecoveryCodes
  # Enrollment saves these alongside credential changes. Return the plaintext
  # once for display, keeping only hashes on the user record.
  def self.prepare(user)
    length = user.class.otp_backup_code_length.to_i
    count = user.class.otp_number_of_backup_codes.to_i
    codes = Array.new(count) { SecureRandom.hex(length) }
    user.otp_backup_codes = codes.map { |code| Devise::Encryptor.digest(user.class, code) }
    codes
  end

  def self.rotate!(user)
    codes = prepare(user)
    user.save!
    UserMailer.two_factor_recovery_codes_changed(user).deliver_later!
    codes
  end
end
