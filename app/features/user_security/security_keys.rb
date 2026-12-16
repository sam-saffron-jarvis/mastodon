# frozen_string_literal: true

module UserSecurity::SecurityKeys
  Enrollment = Data.define(:credential, :recovery_codes, :first_key)
  Removal = Data.define(:credential, :event)

  def self.verify_assertion(user_id, credential, challenge:)
    stored = Mastodon::Persistence.with_pg_errors do
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        WebauthnCredentialQueries::OwnedForAuthentication.call(db, user_id:, external_id: credential.id)
      end
    end
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find WebauthnCredential" unless stored

    # The verifier raises on an invalid assertion. Only advance the exact key
    # and counter it verified; deletion or another successful use wins the race.
    credential.verify(challenge, public_key: stored.public_key, sign_count: stored.sign_count)
    new_count = Integer(credential.sign_count, exception: false)
    return false unless new_count && (0...WebauthnCredential::SIGN_COUNT_LIMIT).cover?(new_count)

    Mastodon::Persistence.with_pg_errors do
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        !!WebauthnCredentialQueries::AdvanceVerifiedSignCount.call(
          db, id: stored.id, user_id:, verified_key: stored.public_key, verified_count: stored.sign_count,
              new_count:, used_at: Time.current.floor(6)
        )
      end
    end
  rescue WebAuthn::Error
    false
  end

  def self.ensure_handle!(user)
    return user.webauthn_id if user.webauthn_id

    UserSecurity.with_lock(user.id) do
      owner = User.find(user.id)
      owner.update!(webauthn_id: WebAuthn.generate_user_id) unless owner.webauthn_id
      owner.webauthn_id
    end
  end

  def self.enroll(user, external_id:, public_key:, nickname:, sign_count:)
    result = UserSecurity.with_lock(user.id) do
      owner = User.find(user.id)
      key = WebauthnCredential.register_for_user(owner.id, external_id:, public_key:, nickname:, sign_count:)
      next Enrollment.new(credential: key, recovery_codes: nil, first_key: false) unless key.persisted?

      if owner.otp_backup_codes.blank?
        codes = UserSecurity::RecoveryCodes.prepare(owner)
        owner.save!
      end
      first_key = WebauthnCredential.count_for_user(owner.id) == 1
      Enrollment.new(credential: key, recovery_codes: codes, first_key:)
    end
    user.invalidate_security_key_preload if result.credential.persisted?
    result
  end

  def self.remove(user, credential_id)
    result = UserSecurity.with_lock(user.id) do
      owner = User.find(user.id)
      key = WebauthnCredential.remove_owned(owner.id, credential_id)
      next unless key

      event = if WebauthnCredential.enabled_for?(owner.id)
                :credential_deleted
              elsif owner.otp_enabled?
                :webauthn_disabled
              else
                UserSecurity::TwoFactorSettings.clear_locked_otp!(owner, keep_recovery_codes: false)
                :two_factor_disabled
              end
      Removal.new(credential: key, event:)
    end
    user.invalidate_security_key_preload if result
    result
  end
end
