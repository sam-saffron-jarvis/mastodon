# frozen_string_literal: true

module UserSecurity::LoginAccess
  # Keep the owner lock through deletion. Browser tokens need an explicit
  # disconnect after commit; history, keys and the invite request cascade.
  def self.remove!(user_id)
    Mastodon::Persistence.with_pg_errors do
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
        if UserSecurity::Queries::LockUser.call(db, id: user_id)
          BrowserSessions.revoke_for_locked_user(db, transaction, user_id)
          UserQueries::Delete.call(db, id: user_id)
        end
        yield transaction
      end
    end
  end

  def self.disable!(user)
    user.update!(disabled: true)
    user.redis.publish("timeline:system:#{user.account.id}", { event: :kill }.to_json)
  end

  def self.enable!(user)
    user.update!(disabled: false)
    user.send_confirmation_instructions if user.confirmation_sent_at.nil? && user.confirmed_at.nil?
  end
end
