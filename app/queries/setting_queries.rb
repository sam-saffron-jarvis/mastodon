# frozen_string_literal: true

module SettingQueries
  extend Qsql::Queries

  ByKey = one <<~SQL
    SELECT value
    FROM settings
    WHERE var = :key
    LIMIT 1
  SQL
end
