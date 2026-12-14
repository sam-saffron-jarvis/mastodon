# frozen_string_literal: true

class Admin::DistributeAnnouncementNotificationWorker
  include Sidekiq::IterableJob
  include BulkMailingConcern

  def build_enumerator(announcement_id, cursor:)
    @announcement = Announcement.find(announcement_id)

    array_enumerator(@announcement.scope_for_notification.to_a.each_slice(1_000).to_a, cursor: cursor || 0)
  rescue Mastodon::Persistence::RecordNotFound
    nil
  end

  def each_iteration(batch_of_users, _announcement_id)
    push_bulk_mailer(UserMailer, :announcement_published, batch_of_users.map { |user| [user.id, @announcement.id] })
  end
end
