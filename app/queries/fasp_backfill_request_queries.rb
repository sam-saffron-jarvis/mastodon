# frozen_string_literal: true

# Every remaining statement against fasp_backfill_requests. The
# Fasp::BackfillRequest ActiveRecord model is retired; this module is the only
# application-level SQL surface for the table.
module FaspBackfillRequestQueries
  extend Qsql::Queries

  fragment :columns, 'id, fasp_provider_id, category, cursor, fulfilled, max_count, created_at, updated_at'

  Find = one 'SELECT {columns} FROM fasp_backfill_requests WHERE id = :id LIMIT 1'

  FindOwned = one <<~SQL
    SELECT {columns} FROM fasp_backfill_requests
    WHERE id = :id AND fasp_provider_id = :fasp_provider_id
    LIMIT 1
  SQL

  Insert = one <<~SQL
    INSERT INTO fasp_backfill_requests (fasp_provider_id, category, cursor, fulfilled, max_count, created_at, updated_at)
    VALUES (:fasp_provider_id, :category, :cursor, :fulfilled, :max_count, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE fasp_backfill_requests
    SET category = :category, cursor = :cursor, fulfilled = :fulfilled, max_count = :max_count, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  DeleteForProvider = exec 'DELETE FROM fasp_backfill_requests WHERE fasp_provider_id = :fasp_provider_id'

  Count = value 'SELECT COUNT(*) FROM fasp_backfill_requests'
end
