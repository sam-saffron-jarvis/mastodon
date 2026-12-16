# frozen_string_literal: true

class Announcements::Broadcast
  include Redisable

  BATCH_SIZE = 1_000

  def self.call(payload)
    new.call(payload)
  end

  def call(payload)
    cutoff = User::Activity::ACTIVE_DURATION.ago
    after_id = nil
    loop do
      rows = Announcement.read { |db| Announcements::Queries::BroadcastAccounts.call(db, cutoff:, after_id:, limit: BATCH_SIZE) }
      rows.each do |row|
        channel = "timeline:#{row.account_id}"
        redis.publish(channel, payload) if redis.exists?("subscribed:#{channel}")
      end
      break if rows.size < BATCH_SIZE

      after_id = rows.last.user_id
    end
  end
end
