# frozen_string_literal: true

module BulkImportRowQueries
  extend Qsql::Queries

  fragment :columns, 'id, data, created_at, updated_at, bulk_import_id'

  Find = one 'SELECT {columns} FROM bulk_import_rows WHERE id = :id LIMIT 1'

  Exists = value 'SELECT 1 AS present FROM bulk_import_rows WHERE id = :id LIMIT 1'

  Rows = many <<~SQL
    SELECT {columns} FROM bulk_import_rows
    WHERE (:bulk_import_id::bigint IS NULL OR bulk_import_id = :bulk_import_id::bigint)
      AND (:ids::bigint[] IS NULL OR id = ANY(:ids::bigint[]))
    ORDER BY id ASC
    LIMIT :limit OFFSET :offset
  SQL

  Insert = one <<~SQL
    INSERT INTO bulk_import_rows (data, created_at, updated_at, bulk_import_id)
    VALUES (:data::text::jsonb, :created_at, :updated_at, :bulk_import_id)
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM bulk_import_rows WHERE id = :id'

  DeleteWhere = exec <<~SQL
    DELETE FROM bulk_import_rows
    WHERE (:bulk_import_id::bigint IS NULL OR bulk_import_id = :bulk_import_id::bigint)
      AND (:ids::bigint[] IS NULL OR id = ANY(:ids::bigint[]))
  SQL

  DeleteForImport = exec 'DELETE FROM bulk_import_rows WHERE bulk_import_id = :bulk_import_id'
end
