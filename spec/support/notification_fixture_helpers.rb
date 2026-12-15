# frozen_string_literal: true

module NotificationFixtureHelpers
  module Queries
    extend Qsql::Queries

    FixtureInbox = many <<~SQL
      SELECT id, from_account_id, type, filtered
      FROM notifications WHERE account_id = :account_id
      ORDER BY id DESC LIMIT 100
    SQL

    InboxCount = value 'SELECT count(*) FROM notifications WHERE account_id = :account_id'
  end

  # These examples populate small inboxes. Read the stored rows independently
  # of the endpoint's visibility, pagination and grouping logic.
  def stored_notifications(account)
    Notification.read { |db| Queries::FixtureInbox.call(db, account_id: account.id) }
  end

  def stored_notification_count(account)
    Notification.read { |db| Queries::InboxCount.call(db, account_id: account.id) }
  end

  def seed_pending_request(account_id:, from_account_id:, notifications_count:)
    now = Time.current.floor(6)
    NotificationRequest.write do |db|
      NotificationRequestQueries::Insert.call(db, account_id:, from_account_id:, notifications_count:,
                                              created_at: now, updated_at: now, last_status_id: nil)
    end
  end
end
