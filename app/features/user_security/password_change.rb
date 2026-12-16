# frozen_string_literal: true

module UserSecurity::PasswordChange
  def self.admin_reset!(user)
    replace!(user, SecureRandom.hex)
    user.send_reset_password_instructions
  end

  def self.replace!(user, password)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do
      user.update!(password: password)
      user.revoke_sessions!
    end
    revoke_oauth!(user)
  end

  # Devise persists a successful token reset before returning to its
  # controller. Revoke now, but do not rerun the password write.
  def self.after_token_reset(user)
    user.revoke_sessions!
    revoke_oauth!(user)
  end

  def self.revoke_oauth!(user)
    Doorkeeper::AccessGrant.revoke_for_owner!(user.id)
    Doorkeeper::AccessToken.revoke_for_owner!(user.id) do |token_ids|
      Web::PushSubscription.delete_for_tokens(token_ids)
      payload = { event: :kill }.to_json
      user.redis.pipelined do |pipeline|
        token_ids.each { |token_id| pipeline.publish("timeline:access_token:#{token_id}", payload) }
      end
    end
  end
end
