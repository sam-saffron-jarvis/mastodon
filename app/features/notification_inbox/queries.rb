# frozen_string_literal: true

module NotificationInbox
  module Queries
    extend Qsql::Queries

    fragment :columns, <<~SQL
      id, account_id, created_at, updated_at, filtered,
      from_account_id, activity_id, activity_type, group_key, type
    SQL

    OwnedNotification = one <<~SQL
      SELECT {columns}
      FROM notifications
      WHERE account_id = :account_id AND id = :id
    SQL

    OwnedGroup = many <<~SQL
      SELECT {columns}
      FROM notifications
      WHERE account_id = :account_id AND group_key = :group_key
    SQL
  end
end
