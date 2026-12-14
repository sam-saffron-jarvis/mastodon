# frozen_string_literal: true

# Replacement for the retired AnnouncementMute ActiveRecord model. The dismiss
# write, the serializer's read flag and both dependent destroys are named
# statements; nothing else touched the table.
module AnnouncementMutes
  module_function

  # `AnnouncementMute.find_or_create_by!(account:, announcement:)`: find first,
  # then create inside a savepoint. Rails 8.1 routes that through
  # `create_or_find_by!`: the uniqueness validation runs inside the savepoint,
  # and a lost INSERT race rolls back only that savepoint and re-reads the
  # winner, under `FOR UPDATE` when an outer transaction is open.
  def dismiss!(account_id:, announcement_id:)
    existing = AnnouncementMuteQueries.db do |db|
      AnnouncementMuteQueries::FindId.call(db, account_id:, announcement_id:)
    end
    return existing if existing

    AnnouncementMuteQueries.translate_errors do
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |tx_db, _transaction|
        raise_taken!(account_id:, announcement_id:) if AnnouncementMuteQueries::Exists.call(tx_db, account_id:, announcement_id:)

        # Rails binds microseconds; PG rounds a raw nanosecond timestamp.
        AnnouncementMuteQueries::Insert.call(tx_db, account_id:, announcement_id:, now: Time.now.utc.floor(6))
      end
    end
  rescue Mastodon::Persistence::RecordNotUnique
    # `create_or_find_by!` rescues every uniqueness failure, then retries the
    # original relation attributes. A vanished winner raises RecordNotFound.
    query = if ApplicationRecord.current_transaction.open?
              AnnouncementMuteQueries::LockedFindId
            else
              AnnouncementMuteQueries::FindId
            end
    row = AnnouncementMuteQueries.db { |db| query.call(db, account_id:, announcement_id:) }
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find AnnouncementMute" unless row

    row
  end

  # The retired model's `validates :account_id, uniqueness: { scope: :announcement_id }`
  # error. Keep the Active Model record only long enough for the stock 422 text.
  def raise_taken!(account_id:, announcement_id:)
    candidate = Entry.new(account_id:, announcement_id:)
    candidate.errors.add(:account_id, :taken)
    raise Mastodon::Persistence::RecordInvalid, candidate
  end

  # A non-persisted value object, not an ActiveRecord model.
  class Entry
    include ActiveModel::Model

    attr_accessor :account_id, :announcement_id

    def self.i18n_scope = :activerecord
  end

  # `object.announcement_mutes.exists?(account: current_user.account)`, with the
  # same lack of a published filter and the same false for a missing viewer.
  def muted?(account_id:, announcement_id:, source: nil)
    return false if account_id.nil? || announcement_id.nil?

    row = AnnouncementMuteQueries.db(source: source || Qsql.source) do |db|
      AnnouncementMuteQueries::Exists.call(db, account_id:, announcement_id:)
    end
    !row.nil?
  end

  # `dependent: :destroy` on Account, keeping the same pre-delete slot.
  def delete_for_account(account_id)
    AnnouncementMuteQueries.db { |db| AnnouncementMuteQueries::DeleteForAccount.call(db, account_id:) }
  end

  # `dependent: :destroy` on Announcement, ahead of the reactions dependent.
  def delete_for_announcement(announcement_id)
    AnnouncementMuteQueries.db { |db| AnnouncementMuteQueries::DeleteForAnnouncement.call(db, announcement_id:) }
  end
end
