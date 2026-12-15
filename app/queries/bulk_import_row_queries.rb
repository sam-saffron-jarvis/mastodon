# frozen_string_literal: true

module BulkImportRowQueries
  extend Qsql::Queries

  fragment :columns, 'id, data, created_at, updated_at, bulk_import_id'

  Find = one 'SELECT {columns} FROM bulk_import_rows WHERE id = :id LIMIT 1'

  Exists = value 'SELECT 1 AS present FROM bulk_import_rows WHERE id = :id LIMIT 1'

  # Imports are size-limited before storage. Preserve the former hard read ceiling.
  ForImport = many 'SELECT {columns} FROM bulk_import_rows WHERE bulk_import_id = :bulk_import_id ORDER BY id LIMIT 100000'
  CountForImport = value 'SELECT COUNT(*) FROM bulk_import_rows WHERE bulk_import_id = :bulk_import_id'
  ImportIdForRow = value 'SELECT bulk_import_id FROM bulk_import_rows WHERE id = :id LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO bulk_import_rows (data, created_at, updated_at, bulk_import_id)
    VALUES (:data::text::jsonb, :created_at, :updated_at, :bulk_import_id)
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM bulk_import_rows WHERE id = :id'

  # Retain the existing grant label but require an exact import.
  DeleteWhere = exec 'DELETE FROM bulk_import_rows WHERE bulk_import_id = :bulk_import_id'
end
