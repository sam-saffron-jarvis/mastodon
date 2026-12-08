# frozen_string_literal: true

module NativeNotificationDismissQueries
  extend Qsql::Queries

  OwnedNotification = one <<~SQL
    SELECT notifications.*
    FROM notifications
    WHERE account_id = :account_id AND id = :id
  SQL
end
