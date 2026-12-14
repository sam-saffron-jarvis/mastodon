# frozen_string_literal: true

module GeneratedAnnualReportQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, data, schema_version, share_key, viewed_at, year, created_at, updated_at'

  FindById = one "SELECT #{COLUMNS} FROM generated_annual_reports WHERE id = :id LIMIT 1"
  FindByAccountAndYear = one "SELECT #{COLUMNS} FROM generated_annual_reports WHERE account_id = :account_id AND year = :year ORDER BY id ASC LIMIT 1"
  FindByAccountYearShareKey = one "SELECT #{COLUMNS} FROM generated_annual_reports WHERE account_id = :account_id AND year = :year AND share_key = :share_key ORDER BY id ASC LIMIT 1"
  Exists = value 'SELECT 1 AS one FROM generated_annual_reports WHERE account_id = :account_id AND year = :year LIMIT 1'
  PendingForAccount = many "SELECT #{COLUMNS} FROM generated_annual_reports WHERE account_id = :account_id AND viewed_at IS NULL ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM generated_annual_reports'

  Insert = one <<~SQL
    INSERT INTO generated_annual_reports (account_id, data, schema_version, share_key, viewed_at, year, created_at, updated_at)
    VALUES (:account_id, CAST(:data AS jsonb), :schema_version, :share_key, :viewed_at, :year, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  MarkViewed = exec 'UPDATE generated_annual_reports SET viewed_at = :now, updated_at = :now WHERE id = :id'

  DeleteForAccount = exec 'DELETE FROM generated_annual_reports WHERE account_id = :account_id'
end
