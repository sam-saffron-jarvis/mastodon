# frozen_string_literal: true

module NotificationRequests
  MAX_MEANINGFUL_COUNT = NotificationRequest::MAX_MEANINGFUL_COUNT
  CLEANUP_BATCH_SIZE = 1_000

  module_function

  def find(id)
    cast = cast_id(id)
    row = read { |db| NotificationRequestQueries::Find.call(db, id: cast) } if cast
    raise Mastodon::Persistence::RecordNotFound, "Couldn't find NotificationRequest with 'id'=#{id.inspect}" unless row

    from_row(row)
  end

  def exists?(id)
    cast = cast_id(id)
    cast ? !read { |db| NotificationRequestQueries::Exists.call(db, id: cast) }.nil? : false
  end

  def count
    read { |db| NotificationRequestQueries::Count.call(db) }
  end

  def find_owned(account_id, id)
    cast = cast_id(id)
    row = read { |db| Queries::OwnedById.call(db, account_id:, id: cast) } if cast
    raise Mastodon::Persistence::RecordNotFound unless row

    from_row(row)
  end

  def from_sender(account_id, from_account_id)
    row = read { |db| Queries::BySender.call(db, account_id:, from_account_id:) }
    from_row(row) if row
  end

  def filtered_count(account_id, from_account_id, limit:)
    read { |db| Queries::FilteredNotificationCount.call(db, account_id:, from_account_id:, limit:) }
  end

  def selected(account_id, ids)
    return [] if ids.empty?

    ids = ids.filter_map { |id| cast_id(id) }.uniq
    rows = read { |db| Queries::OwnedSelection.call(db, account_id:, ids:) }
    rows.map { |row| from_row(row) }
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

    read do |db|
      rows = Queries::Page.variant(*parts).call(db, **binds)
      rows.reverse! if ascending
      senders = HomeStatusPage.load_authors(db, rows.map(&:from_account_id).uniq)
      statuses = Status.find_many(rows.filter_map(&:last_status_id).uniq).index_by(&:id)

      rows.map do |row|
        from_row(row).tap do |request|
          request.from_account = senders.fetch(row.from_account_id)
          request.preload_last_status(statuses[row.last_status_id])
        end
      end
    end
  end

  def from_row(row)
    NotificationRequest.new(row.to_h)
  end

  # Record the latest filtered mention/quote from a sender, opening a request
  # or refreshing its preview and count when one already exists.
  def record_filtered!(account_id:, from_account_id:, last_status_id:)
    return unless account_id && from_account_id && last_status_id

    existing = from_sender(account_id, from_account_id)
    count = filtered_count(account_id, from_account_id, limit: MAX_MEANINGFUL_COUNT)
    now = Time.now.utc
    row = write do |db|
      if existing
        update_request(db, id: existing.id, account_id:, previous_sender_id: from_account_id,
                           notifications_count: count, updated_at: now, last_status_id:, replace_last_status: true)
      else
        NotificationRequestQueries::Insert.call(db, notifications_count: count, created_at: now, updated_at: now,
                                                    account_id:, from_account_id:, last_status_id:)
      end
    end
    from_row(row) if row
  end

  def update_preview!(request, last_status_id:)
    count = filtered_count(request.account_id, request.from_account_id, limit: MAX_MEANINGFUL_COUNT)
    write do |db|
      update_request(db, id: request.id, account_id: request.account_id, previous_sender_id: request.from_account_id,
                         notifications_count: count, updated_at: Time.now.utc, last_status_id:, replace_last_status: true)
    end
  end

  def reassign_sender!(request, sender_id)
    count = filtered_count(request.account_id, sender_id, limit: MAX_MEANINGFUL_COUNT)
    write do |db|
      update_request(db, id: request.id, account_id: request.account_id, previous_sender_id: request.from_account_id,
                         new_sender_id: sender_id, notifications_count: count, updated_at: Time.now.utc,
                         replace_last_status: false)
    end
    request
  end

  def reconsider_existence!(request)
    write { |db| reconcile_after_removal(db, request) }
  end

  # The caller holds the notification lock first. Count in a new statement
  # after waiting for the request, so concurrent dismissals are visible.
  def reconcile_after_removal(db, request)
    locked = update_request(db, id: request.id, account_id: request.account_id, previous_sender_id: request.from_account_id,
                                replace_last_status: false, lock_only: true)
    return unless locked

    count = filtered_count(locked.account_id, locked.from_account_id, limit: MAX_MEANINGFUL_COUNT)
    if count.zero?
      NotificationRequestQueries::Delete.call(db, id: locked.id, account_id: locked.account_id, from_account_id: locked.from_account_id)
      return true
    end

    update_request(db, id: locked.id, account_id: locked.account_id, previous_sender_id: locked.from_account_id,
                       notifications_count: count, updated_at: Time.now.utc, replace_last_status: false)
    true
  end

  def accept!(request)
    delete_request!(request)
  end

  def dismiss!(request)
    delete_request!(request)
  end

  def remove_from_sender(account_id, from_account_id)
    request = from_sender(account_id, from_account_id)
    dismiss!(request) if request
  end

  def each_sent_by(from_account_id)
    return enum_for(__method__, from_account_id) unless block_given?

    before_id = nil
    loop do
      statement = before_id ? NotificationRequestQueries::SenderBatch.variant(:before) : NotificationRequestQueries::SenderBatch
      binds = before_id ? { from_account_id:, before_id: } : { from_account_id: }
      rows = read { |db| statement.call(db, **binds, limit: CLEANUP_BATCH_SIZE) }
      break if rows.empty?

      rows.each { |row| yield from_row(row) }
      break if rows.size < CLEANUP_BATCH_SIZE

      before_id = rows.last.id
    end
  end

  def update_request(db, id:, account_id:, previous_sender_id:, replace_last_status:, lock_only: false,
                     new_sender_id: nil, notifications_count: nil, last_status_id: nil, updated_at: nil)
    NotificationRequestQueries::Update.call(
      db,
      id:, account_id:, previous_sender_id:, new_sender_id:, lock_only:,
      notifications_count:, replace_last_status:,
      last_status_id: (last_status_id if replace_last_status),
      updated_at: (updated_at unless lock_only)
    )
  end

  def delete_request!(request)
    write do |db|
      NotificationRequestQueries::Delete.call(db, id: request.id, account_id: request.account_id, from_account_id: request.from_account_id)
    end
    request
  end
  private_class_method :update_request, :delete_request!

  def cast_id(id)
    cast = StatusGraph::Record::ID_TYPE.cast(id)
    cast if cast && StatusGraph::Record::ID_RANGE.cover?(cast)
  end
  private_class_method :cast_id

  def read(&block)
    Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
  end
  private_class_method :read

  def write(&block)
    Mastodon::Persistence.with_pg_errors do
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
        yield(db, transaction)
      end
    end
  end
  private_class_method :write
end
