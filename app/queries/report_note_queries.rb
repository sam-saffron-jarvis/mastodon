# frozen_string_literal: true

module ReportNoteQueries
  extend Qsql::Queries

  COLUMNS = 'id, content, account_id, report_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM report_notes WHERE id = :id LIMIT 1"
  ByReportId = many "SELECT #{COLUMNS} FROM report_notes WHERE report_id = :report_id ORDER BY id ASC"
  ByAccountId = many "SELECT #{COLUMNS} FROM report_notes WHERE account_id = :account_id ORDER BY id ASC"
  ByIds = many "SELECT #{COLUMNS} FROM report_notes WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM report_notes'

  Insert = one <<~SQL
    INSERT INTO report_notes (content, account_id, report_id, created_at, updated_at)
    VALUES (:content, :account_id, :report_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE report_notes SET content = :content, account_id = :account_id, report_id = :report_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM report_notes WHERE id = :id'
  DeleteByReportId = exec 'DELETE FROM report_notes WHERE report_id = :report_id'
end
