# frozen_string_literal: true

module NotificationInbox
  module_function

  # Clearing deliberately does not run the per-notification destroy callback.
  def clear(account_id)
    Notification.write do |db|
      NotificationQueries::DeleteWhere.variant(:account_id).call(db, account_id:)
    end
  end

  def dismiss(account_id, id)
    notification = owned_notification(account_id, id)
    raise Mastodon::Persistence::RecordNotFound unless notification

    notification.destroy!
  end

  def dismiss_group(account_id, group_key)
    if group_key.start_with?('ungrouped-')
      owned_notification(account_id, group_key.delete_prefix('ungrouped-').to_i)&.destroy
    else
      # As with destroy_all, take one snapshot of the matching rows, then run
      # each destroy in its own transaction. A missing group is a no-op.
      rows = Notification.read { |db| Queries::OwnedGroup.call(db, account_id:, group_key:) }
      rows.each { |row| Notification.from_row(row).destroy }
    end
  end

  def owned_notification(account_id, id)
    id = Notification.cast_id(id)
    return if id.nil?

    row = Notification.read { |db| Queries::OwnedNotification.call(db, account_id:, id:) }
    Notification.from_row(row) if row
  end
  private_class_method :owned_notification
end
