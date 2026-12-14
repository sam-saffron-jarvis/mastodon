# frozen_string_literal: true

class Scheduler::ScheduledStatusesScheduler
  include Sidekiq::Worker

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.hour.to_i

  def perform
    publish_scheduled_statuses!
    publish_scheduled_announcements!
    unpublish_expired_announcements!
  end

  private

  def publish_scheduled_statuses!
    NativeScheduledStatus.each_due(time_due_at) do |scheduled_status|
      PublishScheduledStatusWorker.perform_at(scheduled_status.scheduled_at, scheduled_status.id)
    end
  end

  def publish_scheduled_announcements!
    Announcement.scheduled_due(time_due_at).each do |announcement|
      PublishScheduledAnnouncementWorker.perform_at(announcement.scheduled_at, announcement.id)
    end
  end

  def unpublish_expired_announcements!
    Announcement.ending_due(Time.now.utc).each do |announcement|
      announcement.update!(published: false, scheduled_at: nil)
    end
  end

  def time_due_at
    Time.now.utc + NativeScheduledStatus::MINIMUM_OFFSET
  end
end
