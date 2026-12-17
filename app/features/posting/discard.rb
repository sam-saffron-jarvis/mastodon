# frozen_string_literal: true

module Posting::Discard
  def self.call(status, include_already_discarded: false, db: nil, transaction: nil)
    return false unless status.persisted?

    discarded_at = if db && transaction
                     Mastodon::Persistence.with_pg_errors { discard_in(db, transaction, status, include_already_discarded) }
                   else
                     Status.write { |connection, tx| discard_in(connection, tx, status, include_already_discarded) }
                   end
    return false unless discarded_at

    status.record_discard!(discarded_at)
    true
  end

  def self.discard_in(db, transaction, status, include_already_discarded)
    id = status.id
    current = Posting::Queries::LockForDiscard.call(db, id:)
    return unless current
    raise Mastodon::Persistence::RecordNotFound unless status.stored_identity?(current)
    return if current.deleted_at && !include_already_discarded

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
  private_class_method :discard_in
end
