# frozen_string_literal: true

module UserSecurity
  # Browser sessions and security keys share a lock order: lock the owning
  # user before writing dependent records.
  def self.with_lock(user_id)
    Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
      raise Mastodon::Persistence::RecordNotFound unless Queries::LockUser.call(db, id: user_id)

      yield db, transaction
    end
  end
end
