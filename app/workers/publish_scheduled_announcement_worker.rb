# frozen_string_literal: true

class PublishScheduledAnnouncementWorker
  include Sidekiq::Worker
  include Redisable

  def perform(announcement_id)
    announcement = Announcement.find(announcement_id)
    return unless announcement.published? || announcement.scheduled_at&.past?

    # Resolve links before taking a writer lease. The UPDATE rejects stale work.
    status_ids = Status.from_text(announcement.text).map(&:id)
    row = Announcement.write('Announcements::Queries::PrepareBroadcast') do |db|
      Announcements::Queries::PrepareBroadcast.call(db, id: announcement.id, text: announcement.text, status_ids:, now: Time.now.utc)
    end
    return unless row

    payload = InlineRenderer.render(Announcement.from_row(row), nil, :announcement)
    payload = { event: :announcement, payload: payload }.to_json

    FeedManager.instance.with_active_accounts do |account|
      redis.publish("timeline:#{account.id}", payload) if redis.exists?("subscribed:timeline:#{account.id}")
    end
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
