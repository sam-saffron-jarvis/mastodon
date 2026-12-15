# frozen_string_literal: true

module BulkImportQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, finished_at, imported_items, likely_mismatched, missing_status,
    original_filename, overwrite, processed_items, state, total_items,
    type, created_at, updated_at, account_id
  SQL

  Find = one 'SELECT {columns} FROM bulk_imports WHERE id = :id LIMIT 1'

  Exists = value 'SELECT EXISTS (SELECT 1 FROM bulk_imports WHERE id = :id)'

  Count = value 'SELECT COUNT(*) FROM bulk_imports'

  Rows = many <<~SQL
    SELECT {columns} FROM bulk_imports
    WHERE (:account_id::bigint IS NULL OR account_id = :account_id::bigint)
      AND (:id::bigint IS NULL OR id = :id::bigint)
      AND (:state::integer IS NULL OR state = :state::integer)
      AND (:type::integer IS NULL OR type = :type::integer)
      AND (:older_than::timestamp IS NULL OR created_at <= :older_than::timestamp)
    ORDER BY id DESC
    LIMIT :limit OFFSET :offset
  SQL

  Insert = one <<~SQL
    INSERT INTO bulk_imports
      (finished_at, imported_items, likely_mismatched, missing_status, original_filename,
       overwrite, processed_items, state, total_items, type, created_at, updated_at, account_id)
    VALUES
      (:finished_at, :imported_items, :likely_mismatched, :missing_status, :original_filename,
       :overwrite, :processed_items, :state, :total_items, :type, :created_at, :updated_at, :account_id)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE bulk_imports
    SET finished_at = :finished_at, imported_items = :imported_items,
        likely_mismatched = :likely_mismatched, missing_status = :missing_status,
        original_filename = :original_filename, overwrite = :overwrite,
        processed_items = :processed_items, state = :state, total_items = :total_items,
        type = :type, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Schedule = exec <<~SQL
    UPDATE bulk_imports SET state = :scheduled, updated_at = :now
    WHERE id = :id AND account_id = :account_id AND state = :unconfirmed
  SQL

  Cancel = exec <<~SQL
    DELETE FROM bulk_imports WHERE id = :id AND account_id = :account_id AND state = :unconfirmed
  SQL

  IncrementProcessed = exec <<~SQL
    UPDATE bulk_imports SET processed_items = processed_items + 1 WHERE id = :id
  SQL

  IncrementImported = exec <<~SQL
    UPDATE bulk_imports SET imported_items = imported_items + 1 WHERE id = :id
  SQL

  Delete = exec 'DELETE FROM bulk_imports WHERE id = :id'

  DeleteWhere = exec <<~SQL
    DELETE FROM bulk_imports
    WHERE (:account_id::bigint IS NULL OR account_id = :account_id::bigint)
      AND (:id::bigint IS NULL OR id = :id::bigint)
      AND (:state::integer IS NULL OR state = :state::integer)
      AND (:type::integer IS NULL OR type = :type::integer)
      AND (:older_than::timestamp IS NULL OR created_at <= :older_than::timestamp)
  SQL
end
