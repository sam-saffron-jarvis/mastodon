# frozen_string_literal: true

module UserSecurity::PasswordChange
  def self.admin_reset!(user)
    replace!(user, SecureRandom.hex)
    user.send_reset_password_instructions
  end

  def self.replace!(user, password)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do
      user.update!(password: password)
      BrowserSessions.revoke_all(user.id)
    end
    revoke_oauth!(user)
  end

  # Devise persists a successful token reset before returning to its
  # controller. Revoke now, but do not rerun the password write.
  def self.after_token_reset(user)
    BrowserSessions.revoke_all(user.id)
    revoke_oauth!(user)
  end

  def self.revoke_oauth!(user)
    Doorkeeper::AccessGrant.revoke_for_owner!(user.id)
    OAuthTokens::Revocation.for_owner!(user.id)
  end
end
