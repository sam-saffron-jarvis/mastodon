# frozen_string_literal: true

module NativeNotificationClearQueries
  extend Qsql::Queries

  DeleteAll = exec <<~SQL
    DELETE FROM notifications WHERE account_id = :account_id
  SQL
end
