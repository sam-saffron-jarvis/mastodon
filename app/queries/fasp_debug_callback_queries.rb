# frozen_string_literal: true

# Every remaining statement against fasp_debug_callbacks. The
# Fasp::DebugCallback ActiveRecord model is retired; this module is the only
# application-level SQL surface for the table.
module FaspDebugCallbackQueries
  extend Qsql::Queries

  fragment :columns, 'id, fasp_provider_id, ip, request_body, created_at, updated_at'

  Count = value 'SELECT count(*) FROM fasp_debug_callbacks'
  Last = one 'SELECT {columns} FROM fasp_debug_callbacks ORDER BY id DESC LIMIT 1'
  Find = one 'SELECT {columns} FROM fasp_debug_callbacks WHERE id = :id LIMIT 1'

  AdminList = many <<~SQL
    SELECT c.id, c.ip, c.request_body, c.created_at, p.name AS provider_name, p.base_url AS provider_url
    FROM fasp_debug_callbacks c
    JOIN fasp_providers p ON p.id = c.fasp_provider_id
    ORDER BY c.created_at DESC, c.id DESC
  SQL

  Insert = one <<~SQL
    INSERT INTO fasp_debug_callbacks (fasp_provider_id, ip, request_body, created_at, updated_at)
    VALUES (:fasp_provider_id, :ip, :request_body, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM fasp_debug_callbacks WHERE id = :id'

  DeleteForProvider = exec 'DELETE FROM fasp_debug_callbacks WHERE fasp_provider_id = :fasp_provider_id'
end
