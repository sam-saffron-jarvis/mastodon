# frozen_string_literal: true

module UserSecurity::SignInActivity
  def self.record(user, new_sign_in: false)
    if user.new_record?
      now = Time.now.utc
      user.last_sign_in_at = user.current_sign_in_at || now
      user.current_sign_in_at = now
      user.increment(:sign_in_count) if new_sign_in
      return
    end

    saved = Mastodon::Persistence.with_pg_errors do
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
        current = UserSecurity::Queries::LockUser.call(db, id: user.id)
        next unless current

        # The user may have been loaded before another login committed. Read
        # the old history under the lock, and write only activity columns.
        now = Time.now.utc.floor(6)
        fields = { last_sign_in_at: current.current_sign_in_at || now, current_sign_in_at: now }
        fields[:sign_in_count] = current.sign_in_count.to_i + 1 if new_sign_in
        fields[:updated_at] = now
        row = UserPersistence::Rows.update_fields(db, user.id, **fields)
        next unless row

        fields.merge(sign_in_count: fields.fetch(:sign_in_count, current.sign_in_count), updated_at: row.updated_at)
      end
    end
    return unless saved

    user.apply_saved_sign_in_activity(saved)
    return unless user.confirmed?

    ActivityTracker.record('activity:logins', user.id)
    return unless user.last_sign_in_at && user.last_sign_in_at < User::Activity::ACTIVE_DURATION.ago

    feed = HomeFeed.new(user.account)
    return if feed.regenerating?

    feed.regeneration_in_progress!
    RegenerationWorker.perform_async(user.account_id)
  end
end
