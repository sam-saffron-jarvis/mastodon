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

  def unread_count(user, limit:, filters:, include_filtered:, grouped:)
    # The marker is a separate read; a concurrent update must not change the
    # boundary between this snapshot and counting matching notifications.
    marker = NativeMarker.notification_last_read_id(user)
    return 0 if limit.zero?

    types = Array(filters[:types])
    types = types.empty? ? Notification::TYPES : types.map(&:to_sym) & Notification::TYPES
    types -= Array(filters[:exclude_types]).map(&:to_sym)
    return 0 if types.empty?

    sender = filters[:account_id].presence unless grouped
    sender_id = Notification.cast_id(sender) if sender
    return 0 if sender && sender_id.nil?

    binds = { account_id: user.account_id, marker:, limit:, sender_id:,
              include_filtered: include_filtered || sender.present?,
              types: (types.map(&:to_s) unless types.size == Notification::TYPES.size) }
    query = if grouped
              grouped_types = filters[:grouped_types].presence
              binds[:grouped_types] = (grouped_types & Notification::GROUPABLE_NOTIFICATION_TYPES.map(&:to_s)) if grouped_types
              binds[:grouped_types] ||= nil
              Queries::GroupedUnread
            else
              Queries::Unread
            end

    Notification.read { |db| query.call(db, **binds) }
  end

  def owned_notification(account_id, id)
    id = Notification.cast_id(id)
    return if id.nil?

    row = Notification.read { |db| Queries::OwnedNotification.call(db, account_id:, id:) }
    Notification.from_row(row) if row
  end
  private_class_method :owned_notification
end
