# frozen_string_literal: true

module NotificationRequests
  module_function

  def find_owned(account_id, id)
    cast = NotificationRequest.cast_id(id)
    row = NotificationRequest.read { |db| Queries::OwnedById.call(db, account_id:, id: cast) } if cast
    raise Mastodon::Persistence::RecordNotFound unless row

    NotificationRequest.from_row(row)
  end

  def from_sender(account_id, from_account_id)
    row = NotificationRequest.read { |db| Queries::BySender.call(db, account_id:, from_account_id:) }
    NotificationRequest.from_row(row) if row
  end

  def filtered_count(account_id, from_account_id, limit:)
    NotificationRequest.read { |db| Queries::FilteredNotificationCount.call(db, account_id:, from_account_id:, limit:) }
  end

  def selected(account_id, ids)
    return [] if ids.empty?

    ids = ids.filter_map { |id| NotificationRequest.cast_id(id) }.uniq
    rows = NotificationRequest.read { |db| Queries::OwnedSelection.call(db, account_id:, ids:) }
    rows.map { |row| NotificationRequest.from_row(row) }
  end

  def page(account_id, limit, cursors)
    return [] if limit.zero?

    ascending = cursors[:min_id].present?
    before_id = cursors[:max_id].presence&.to_i
    after_id = cursors[ascending ? :min_id : :since_id].presence&.to_i
    bounds = StatusGraph::Record::ID_RANGE
    return [] if (before_id && before_id <= bounds.begin) || (after_id && after_id >= bounds.end)

    binds = { account_id:, limit: }
    parts = [ascending ? :ascending : :descending]
    if before_id && bounds.cover?(before_id)
      parts << :before
      binds[:before_id] = before_id
    end
    if after_id && bounds.cover?(after_id)
      parts << :after
      binds[:after_id] = after_id
    end

    NotificationRequest.read do |db|
      rows = Queries::Page.variant(*parts).call(db, **binds)
      rows.reverse! if ascending
      senders = HomeStatusPage.load_authors(db, rows.map(&:from_account_id).uniq)
      statuses = Status.find_many(rows.filter_map(&:last_status_id).uniq).index_by(&:id)

      rows.map do |row|
        NotificationRequest.from_row(row).tap do |request|
          request.from_account = senders.fetch(row.from_account_id)
          request.preload_last_status(statuses[row.last_status_id])
        end
      end
    end
  end
end
