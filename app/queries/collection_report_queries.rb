# frozen_string_literal: true

module CollectionReportQueries
  extend Qsql::Queries

  COLUMNS = 'id, collection_id, report_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM collection_reports WHERE id = :id LIMIT 1"
  FindByCollectionAndReport = one "SELECT #{COLUMNS} FROM collection_reports WHERE collection_id = :collection_id AND report_id = :report_id ORDER BY id ASC LIMIT 1"
  ByReportId = many 'SELECT id, collection_id FROM collection_reports WHERE report_id = :report_id ORDER BY id ASC'
  Count = value 'SELECT COUNT(*) FROM collection_reports'

  Insert = many(<<~SQL).skip_if_empty(:collection_ids)
    INSERT INTO collection_reports (collection_id, report_id, created_at, updated_at)
    SELECT evidence.collection_id, :report_id, :created_at, :updated_at
    FROM unnest(:collection_ids::bigint[]) WITH ORDINALITY AS evidence(collection_id, position)
    ORDER BY evidence.position
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM collection_reports WHERE report_id = :report_id AND id = ANY(:ids::bigint[])'
  DeleteByReportId = exec 'DELETE FROM collection_reports WHERE report_id = :report_id'
end
