# frozen_string_literal: true

module Notifications
  module_function

  def find(id)
    lookup(id) || raise(Mastodon::Persistence::RecordNotFound, "Couldn't find Notification with 'id'=#{id.inspect}")
  end

  def lookup(id)
    cast = cast_id(id)
    row = read { |db| NotificationQueries::Find.call(db, id: cast) } if cast
    from_row(row) if row
  end

  def for_activity(activity)
    return unless activity&.id

    activity_type = Notification.activity_type_for(activity)
    row = read { |db| NotificationQueries::LatestForActivity.call(db, activity_id: activity.id, activity_type:) }
    from_row(row) if row
  end

  def latest_quote_notification
    row = read { |db| NotificationQueries::LatestQuote.call(db) }
    from_row(row) if row
  end

  def exists?(id)
    cast = cast_id(id)
    cast ? !read { |db| NotificationQueries::ExistsById.call(db, id: cast) }.nil? : false
  end

  def count
    read { |db| NotificationQueries::Count.call(db) }
  end

  def from_row(row)
    Notification.new(row.to_h, hydrated: true)
  end

  def record!(notification)
    notification.set_from_account if notification.from_account_id.nil?
    raise Mastodon::Persistence::RecordInvalid, notification unless notification.valid?

    now = Time.current.floor(6)
    notification.created_at ||= now
    notification.updated_at = now
    row = write do |db|
      NotificationQueries::Insert.call(
        db,
        account_id: notification.account_id, from_account_id: notification.from_account_id,
        activity_type: notification.activity_type, activity_id: notification.activity_id,
        type: notification.stored_type, filtered: notification.filtered?, group_key: notification.group_key,
        created_at: notification.created_at, updated_at: notification.updated_at
      )
    end
    notification.id = row.id
    notification.created_at = row.created_at
    notification.updated_at = row.updated_at
    notification
  end

  def remove_activity(activity)
    notification = for_activity(activity)
    return unless notification

    NotificationDelivery::Removal.one(id: notification.id, account_id: notification.account_id)
  end

  def destroy_for_activity(activity)
    NotificationDelivery::Removal.for_activity(activity.id, Notification.activity_type_for(activity))
  end

  def reassign_sender!(record, sender_id)
    row = write do |db|
      NotificationQueries::Update.call(db, id: record.id, previous_sender_id: record.from_account_id,
                                         from_account_id: sender_id, updated_at: Time.current.floor(6))
    end
    return unless row

    record.from_account_id = row.from_account_id
    record.updated_at = row.updated_at
    record.remove_instance_variable(:@from_account) if record.instance_variable_defined?(:@from_account)
    record
  end

  def each_sent_by(from_account_id)
    return enum_for(__method__, from_account_id) unless block_given?

    NotificationDelivery::Removal.each_batch(NotificationQueries::SenderBatch, from_account_id:) do |rows|
      rows.each { |row| yield from_row(row) }
    end
  end

  def cast_id(id)
    cast = StatusGraph::Record::ID_TYPE.cast(id)
    cast if cast && StatusGraph::Record::ID_RANGE.cover?(cast)
  end

  def read(&block)
    Mastodon::Persistence.with_pg_errors { Qsql.source.with(connection_owner: ApplicationRecord, &block) }
  end

  def write(&block)
    Mastodon::Persistence.with_pg_errors do
      Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db, transaction|
        yield(db, transaction)
      end
    end
  end
end
