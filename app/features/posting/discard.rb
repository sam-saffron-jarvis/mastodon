# frozen_string_literal: true

module Posting::Discard
  def self.call(status, include_already_discarded: false)
    return false unless status.persisted?

    discarded_at = Mastodon::Persistence.with_pg_errors do
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
        id = status.id
        current = Posting::Queries::LockForDiscard.call(db, id:)
        next if current.nil? || (current.deleted_at && !include_already_discarded)

        # Sample after the lock wait. An independent discard must not be
        # mistaken for a boost deleted by this original's previous cascade.
        now = Time.now.utc.floor(6)
        Posting::Queries::MarkDiscarded.call(db, id:, now:)
        if current.reblog_of_id.nil?
          Posting::Queries::CascadeToBoosts.call(db, id:, now:, old_deleted_at: current.deleted_at)
        end
        transaction.after_commit { Posting::Updated.call(status) }
        now
      end
    end
    return false unless discarded_at

    status.record_discard!(discarded_at)
    true
  end
end
