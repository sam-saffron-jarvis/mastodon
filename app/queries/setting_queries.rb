# frozen_string_literal: true

module SettingQueries
  extend Qsql::Queries

  COLUMNS = 'id, var, value, created_at, updated_at'

  ByKey = one <<~SQL
    SELECT value
    FROM settings
    WHERE var = :key
    LIMIT 1
  SQL

  RecordByKey = one <<~SQL
    SELECT #{COLUMNS}
    FROM settings
    WHERE var = :var
    LIMIT 1
  SQL

  Insert = one <<~SQL
    INSERT INTO settings (var, value, created_at, updated_at)
    VALUES (:var, :value, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE settings
    SET value = :value, updated_at = :updated_at
    WHERE id = :id
    RETURNING #{COLUMNS}
  SQL

  UpdateByVar = exec <<~SQL
    UPDATE settings
    SET value = :value, updated_at = :updated_at
    WHERE var = :var
  SQL

  DeleteByVar = exec 'DELETE FROM settings WHERE var = :var'
end
