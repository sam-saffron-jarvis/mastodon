# frozen_string_literal: true

module UserSecurity::SignInActivity
  def self.record(user, new_sign_in: false)
    now = Time.now.utc
    user.last_sign_in_at = user.current_sign_in_at || now
    user.current_sign_in_at = now
    user.increment(:sign_in_count) if new_sign_in
    return if user.new_record?

    user.save(validate: false)
    return unless user.confirmed?

    ActivityTracker.record('activity:logins', user.id)
    return unless user.last_sign_in_at && user.last_sign_in_at < User::Activity::ACTIVE_DURATION.ago

    feed = HomeFeed.new(user.account)
    return if feed.regenerating?

    feed.regeneration_in_progress!
    RegenerationWorker.perform_async(user.account_id)
  end
end
