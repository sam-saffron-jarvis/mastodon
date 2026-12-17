# frozen_string_literal: true

module UserSecurity::TwoFactorSettings
  def self.disable_all!(user)
    owner = UserSecurity.with_lock(user.id) do
      current = User.find(user.id)
      WebauthnCredential.remove_all_for_user(current.id)
      clear_locked_otp!(current, keep_recovery_codes: false)
      current
    end
    user.apply_saved_two_factor_settings(owner)
    user.preload_security_keys([])
  end

  # Removing OTP only clears recovery codes when it also removes the last
  # second factor. Consult the key set while holding the same lock as key edits.
  def self.disable_otp!(user)
    result = UserSecurity.with_lock(user.id) do
      owner = User.find(user.id)
      next unless owner.otp_enabled?

      has_keys = WebauthnCredential.enabled_for?(owner.id)
      clear_locked_otp!(owner, keep_recovery_codes: has_keys)
      [owner, has_keys ? :otp_disabled : :two_factor_disabled]
    end
    if result
      owner, event = result
      user.apply_saved_two_factor_settings(owner)
      event
    end
  end

  # The caller has already locked and read the current user.
  def self.clear_locked_otp!(owner, keep_recovery_codes:)
    owner.otp_required_for_login = false
    owner.otp_secret = nil
    owner.otp_backup_codes = [] if !keep_recovery_codes && owner.otp_backup_codes
    owner.save!
  end
end
