# frozen_string_literal: true

module PostUpgradeQueries
  extend Qsql::Queries

  UpdateOstatusWebfinger = exec <<~SQL.squish
    UPDATE accounts
    SET last_webfingered_at = NULL
    WHERE domain = :domain AND protocol = 0 AND last_webfingered_at IS NOT NULL
  SQL
end
