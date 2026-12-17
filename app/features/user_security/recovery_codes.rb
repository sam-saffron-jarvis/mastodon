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
    owner, codes = UserSecurity.with_lock(user.id) do
      current = User.find(user.id)
      generated = prepare(current)
      current.save!
      [current, generated]
    end
    user.apply_saved_recovery_codes(owner)
    UserMailer.two_factor_recovery_codes_changed(user).deliver_later!
    codes
  end
end
