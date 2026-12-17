# frozen_string_literal: true

module NotificationDelivery::Removal
  BATCH_SIZE = 1_000

  # Reconcile the sender on the row actually deleted, not a stale snapshot.
  # A missing (or foreign) ID performs no request write.
  # A dependent may already have been dismissed. Direct inbox dismissal
  # still needs to distinguish missing from deleted for its 404 response.
  def self.one(id:, account_id:, missing_ok: false)
    Notifications.write do |db|
      deleted = NotificationQueries::Delete.call(db, id:, account_id:)
      next missing_ok unless deleted

      request = NotificationRequests.from_sender(account_id, deleted.from_account_id)
      NotificationRequests.reconcile_after_removal(db, request) if request
      true
    end
  end

  def self.for_activity(activity_id, activity_type)
    remove_batches(NotificationQueries::ActivityBatch, activity_id:, activity_type:)
  end

  def self.for_recipient(account_id)
    remove_batches(NotificationQueries::RecipientBatch, account_id:)
  end

  def self.remove_batches(query, **scope)
    each_batch(query, **scope) do |rows|
      rows.each { |row| one(id: row.id, account_id: row.account_id) }
    end
  end
  private_class_method :remove_batches

  def self.each_batch(query, **scope)
    before_id = nil
    loop do
      statement = before_id ? query.variant(:before) : query
      binds = before_id ? scope.merge(before_id:) : scope
      rows = Notifications.read { |db| statement.call(db, **binds, limit: BATCH_SIZE) }
      break if rows.empty?

      yield rows
      break if rows.size < BATCH_SIZE

      before_id = rows.last.id
    end
  end
end
