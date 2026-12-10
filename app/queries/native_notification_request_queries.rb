# frozen_string_literal: true

module NativeNotificationRequestQueries
  extend Qsql::Queries

  OwnedById = one <<~SQL
    SELECT notification_requests.*
    FROM notification_requests
    WHERE account_id = :account_id AND id = :id
  SQL
end
