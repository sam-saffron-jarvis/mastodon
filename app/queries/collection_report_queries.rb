# frozen_string_literal: true

module CollectionReportQueries
  extend Qsql::Queries

  COLUMNS = 'id, collection_id, report_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM collection_reports WHERE id = :id LIMIT 1"
  FindByCollectionAndReport = one "SELECT #{COLUMNS} FROM collection_reports WHERE collection_id = :collection_id AND report_id = :report_id ORDER BY id ASC LIMIT 1"
  ByReportId = many "SELECT #{COLUMNS} FROM collection_reports WHERE report_id = :report_id ORDER BY id ASC"
  ByCollectionId = many "SELECT #{COLUMNS} FROM collection_reports WHERE collection_id = :collection_id ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM collection_reports'

  Insert = one <<~SQL
    INSERT INTO collection_reports (collection_id, report_id, created_at, updated_at)
    VALUES (:collection_id, :report_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM collection_reports WHERE id = :id'
  DeleteByReportId = exec 'DELETE FROM collection_reports WHERE report_id = :report_id'
  DeleteByCollectionId = exec 'DELETE FROM collection_reports WHERE collection_id = :collection_id'
end
