# frozen_string_literal: true

module Announcements::Distribution
  BATCH_SIZE = 1_000

  # The policy authorizes the operator. The write decides whether this send
  # is still valid after an intervening unpublish or another admin's click.
  def self.enqueue!(id)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, tx|
      claimed = Announcements::Queries::ClaimDistribution.call(db, id:, now: Time.now.utc)
      raise Mastodon::Persistence::RecordNotFound unless claimed

      tx.after_commit { Admin::DistributeAnnouncementNotificationWorker.perform_async(id) }
    end
  end

  def self.recipient_count
    Announcement.read { |db| Announcements::Queries::RecipientCount.call(db) }
  end

  # Sidekiq's cursor is the last delivered user ID, not an offset into a
  # changing list. Never hold a database lease while queueing the mailers.
  def self.batches(cursor:)
    Enumerator.new do |out|
      after_id = cursor.to_i
      loop do
        ids = Announcement.read { |db| Announcements::Queries::RecipientBatch.call(db, after_id:, limit: BATCH_SIZE) }
        break if ids.empty?

        after_id = ids.last
        out.yield(ids, after_id)
        break if ids.size < BATCH_SIZE
      end
    end
  end
end
