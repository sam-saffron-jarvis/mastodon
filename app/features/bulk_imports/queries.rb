# frozen_string_literal: true

module BulkImports
  module Queries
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
      ORDER BY CASE WHEN :ascending::boolean THEN id END ASC, id DESC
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
      WHERE id = :id AND account_id = :account_id
      RETURNING {columns}
    SQL

    Schedule = exec <<~SQL
      UPDATE bulk_imports SET state = :scheduled, updated_at = :now
      WHERE id = :id AND account_id = :account_id AND state = :unconfirmed
    SQL

    Cancel = exec <<~SQL
      DELETE FROM bulk_imports WHERE id = :id AND account_id = :account_id AND state = :unconfirmed
    SQL

    StartScheduled = one <<~SQL
      UPDATE bulk_imports SET state = :in_progress, updated_at = :now
      WHERE id = :id AND state = :scheduled
      RETURNING {columns}
    SQL

    FinishProcessing = one <<~SQL
      UPDATE bulk_imports SET state = :finished, finished_at = :now, updated_at = :now
      WHERE id = :id AND state = :in_progress AND (:force::boolean OR processed_items = total_items)
      RETURNING {columns}
    SQL

    fragment :record_progress, <<~SQL
      SET processed_items = processed_items + 1, imported_items = imported_items + :imported,
        state = CASE WHEN processed_items + 1 = total_items THEN :finished ELSE state END,
        finished_at = CASE WHEN processed_items + 1 = total_items THEN :now ELSE finished_at END,
        updated_at = CASE WHEN processed_items + 1 = total_items THEN :now ELSE updated_at END
    SQL

    FailedRow = exec <<~SQL
      UPDATE bulk_imports i {record_progress}
      WHERE i.id = :id AND i.state = :in_progress AND i.processed_items < i.total_items
        AND EXISTS (SELECT 1 FROM bulk_import_rows r WHERE r.id = :row_id AND r.bulk_import_id = i.id)
    SQL

    ImportedRow = exec <<~SQL
      WITH active AS MATERIALIZED (
        SELECT id FROM bulk_imports WHERE id = :id AND state = :in_progress AND processed_items < total_items FOR UPDATE
      ), consumed AS (
        DELETE FROM bulk_import_rows r USING active
        WHERE r.id = :row_id AND r.bulk_import_id = active.id
        RETURNING r.bulk_import_id
      )
      UPDATE bulk_imports i {record_progress}
      FROM consumed WHERE i.id = consumed.bulk_import_id
    SQL

    ExpireBatch = column <<~SQL
      WITH expired AS MATERIALIZED (
        SELECT id FROM bulk_imports WHERE created_at <= :before /*unconfirmed*/ ORDER BY id
        LIMIT :limit FOR UPDATE SKIP LOCKED
      )
      DELETE FROM bulk_imports i USING expired WHERE i.id = expired.id RETURNING i.id
    SQL
    ExpireBatch.optional(:unconfirmed, 'AND state = :state')
    ExpireBatch.variant(:unconfirmed)

    Delete = exec 'DELETE FROM bulk_imports WHERE id = :id AND account_id = :account_id'

    DeleteWhere = exec <<~SQL
      DELETE FROM bulk_imports
      WHERE (COALESCE(:account_id::bigint, :id::bigint, :state::integer, :type::integer) IS NOT NULL OR :older_than::timestamp IS NOT NULL)
        AND (:account_id::bigint IS NULL OR account_id = :account_id::bigint)
        AND (:id::bigint IS NULL OR id = :id::bigint)
        AND (:state::integer IS NULL OR state = :state::integer)
        AND (:type::integer IS NULL OR type = :type::integer)
        AND (:older_than::timestamp IS NULL OR created_at <= :older_than::timestamp)
    SQL
  end
end
