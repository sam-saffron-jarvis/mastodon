# frozen_string_literal: true

class Admin::DistributeAnnouncementNotificationWorker
  include Sidekiq::IterableJob
  include BulkMailingConcern

  def build_enumerator(announcement_id, cursor:)
    Announcements::Distribution.batches(cursor:) if Announcement.exists?(announcement_id)
  end

  def each_iteration(user_ids, announcement_id)
    push_bulk_mailer(UserMailer, :announcement_published, user_ids.map { |id| [id, announcement_id] })
  end
end
