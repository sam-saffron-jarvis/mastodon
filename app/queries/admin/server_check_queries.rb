# frozen_string_literal: true

module Admin::ServerCheckQueries
  extend Qsql::Queries

  COLUMNS = 'id, key, status, severity, ignored, data, checked_at, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM admin_server_checks WHERE id = :id LIMIT 1"
  FindByKey = one "SELECT #{COLUMNS} FROM admin_server_checks WHERE key = :key LIMIT 1"
  ByKeys = many "SELECT #{COLUMNS} FROM admin_server_checks WHERE key = ANY(:keys::text[]) ORDER BY key ASC"

  Insert = one <<~SQL
    INSERT INTO admin_server_checks (key, status, severity, ignored, data, checked_at, created_at, updated_at)
    VALUES (:key, :status, :severity, :ignored, CAST(:data AS jsonb), :checked_at, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE admin_server_checks
    SET key = :key, status = :status, severity = :severity, ignored = :ignored,
        data = CAST(:data AS jsonb), checked_at = :checked_at, updated_at = :updated_at
    WHERE id = :id
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM admin_server_checks WHERE id = :id'
  DeleteAll = exec 'DELETE FROM admin_server_checks'
  SchemaVersions = many 'SELECT version FROM schema_migrations ORDER BY version ASC'
end
