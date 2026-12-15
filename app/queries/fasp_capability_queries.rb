# frozen_string_literal: true

module FaspCapabilityQueries
  extend Qsql::Queries

  fragment :columns, 'id, enabled, name, version, created_at, updated_at, fasp_provider_id'

  Find = one 'SELECT {columns} FROM fasp_capabilities WHERE id = :id LIMIT 1'

  ForProvider = many <<~SQL
    SELECT {columns} FROM fasp_capabilities WHERE fasp_provider_id = :fasp_provider_id ORDER BY id
  SQL

  Enabled = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM fasp_capabilities WHERE fasp_provider_id = :fasp_provider_id AND name = :name AND enabled
    )
  SQL

  Insert = one <<~SQL
    INSERT INTO fasp_capabilities (enabled, name, version, created_at, updated_at, fasp_provider_id)
    VALUES (:enabled, :name, :version, :created_at, :updated_at, :fasp_provider_id)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE fasp_capabilities
    SET enabled = :enabled, name = :name, version = :version,
        fasp_provider_id = :fasp_provider_id, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM fasp_capabilities WHERE id = :id'

  DeleteForProvider = exec 'DELETE FROM fasp_capabilities WHERE fasp_provider_id = :fasp_provider_id'

  DeleteForProviderExceptNames = exec <<~SQL
    DELETE FROM fasp_capabilities
    WHERE fasp_provider_id = :fasp_provider_id
      AND NOT (name = ANY(:names::varchar[]))
  SQL
end
