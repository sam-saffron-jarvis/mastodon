# frozen_string_literal: true

module NotificationInbox
  module_function

  # Clearing deliberately does not run the per-notification destroy callback.
  def clear(account_id)
    Notifications.write do |db|
      NotificationQueries::DeleteWhere.variant(:account_id).call(db, account_id:)
    end
  end

  def remove_from_sender(account_id, from_account_id)
    Notifications.write do |db|
      NotificationQueries::DeleteWhere.variant(:account_id, :from_account_id).call(db, account_id:, from_account_id:)
    end
  end

  def page(account_id, limit:, filters:, cursors:, include_filtered:)
    return [] if limit.zero?

    types = eligible_types(filters)
    return [] if types.empty?

    sender = filters[:account_id].presence
    sender_id = Notifications.cast_id(sender) if sender
    return [] if sender && sender_id.nil?

    ascending = cursors[:min_id].present?
    before_id = cursors[:max_id].presence&.to_i
    after_id = cursors[ascending ? :min_id : :since_id].presence&.to_i
    range = StatusGraph::Record::ID_RANGE
    return [] if (before_id && before_id <= range.begin) || (after_id && after_id >= range.end)

    binds = { account_id:, limit: }
    parts = [ascending ? :ascending : :descending]
    parts << :unfiltered unless include_filtered || sender
    if types.size != Notification::TYPES.size
      parts << :types
      binds[:types] = types.map(&:to_s)
    end
    if sender_id
      parts << :sender
      binds[:sender_id] = sender_id
    end
    if before_id && range.cover?(before_id)
      parts << :before
      binds[:before_id] = before_id
    end
    if after_id && range.cover?(after_id)
      parts << :after
      binds[:after_id] = after_id
    end

    rows = Notifications.read { |db| Queries::InboxPage.variant(*parts).call(db, **binds) }
    rows.reverse! if ascending
    rows.map { |row| Notifications.from_row(row) }
  end

  def find_visible!(account_id, id)
    cast = Notifications.cast_id(id)
    row = Notifications.read { |db| Queries::VisibleNotification.call(db, account_id:, id: cast) } if cast
    raise Mastodon::Persistence::RecordNotFound unless row

    Notifications.from_row(row)
  end

  def find_visible_group!(account_id, group_key)
    return find_visible!(account_id, group_key.delete_prefix('ungrouped-')) if group_key.start_with?('ungrouped-')

    row = Notifications.read { |db| Queries::VisibleGroupRepresentative.call(db, account_id:, group_key:) }
    raise Mastodon::Persistence::RecordNotFound unless row

    Notifications.from_row(row)
  end

  def dismiss(account_id, id)
    id = Notifications.cast_id(id)
    raise Mastodon::Persistence::RecordNotFound unless id && NotificationDelivery::Removal.one(id:, account_id:)
  end

  def dismiss_group(account_id, group_key)
    if group_key.start_with?('ungrouped-')
      id = Notifications.cast_id(group_key.delete_prefix('ungrouped-').to_i)
      NotificationDelivery::Removal.one(id:, account_id:) if id
    else
      # Keep the group snapshot and reconcile each deleted row separately.
      ids = Notifications.read { |db| Queries::OwnedGroupIds.call(db, account_id:, group_key:) }
      ids.each { |id| NotificationDelivery::Removal.one(id:, account_id:) }
    end
  end

  def unread_count(user, limit:, filters:, include_filtered:, grouped:)
    # The marker is a separate read; a concurrent update must not change the
    # boundary between this snapshot and counting matching notifications.
    marker = NativeMarker.notification_last_read_id(user)
    return 0 if limit.zero?

    types = eligible_types(filters)
    return 0 if types.empty?

    sender = filters[:account_id].presence unless grouped
    sender_id = Notifications.cast_id(sender) if sender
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

    Notifications.read { |db| query.call(db, **binds) }
  end

  def eligible_types(filters)
    types = Array(filters[:types])
    types = types.empty? ? Notification::TYPES : types.map(&:to_sym) & Notification::TYPES
    types - Array(filters[:exclude_types]).map(&:to_sym)
  end
  private_class_method :eligible_types
end
