# frozen_string_literal: true

module FaspCapabilityQueries
  extend Qsql::Queries

  fragment :columns, 'id, enabled, name, version, created_at, updated_at, fasp_provider_id'

  Find = one 'SELECT {columns} FROM fasp_capabilities WHERE id = :id LIMIT 1'

  Rows = many <<~SQL
    SELECT {columns} FROM fasp_capabilities
    WHERE (:id::bigint IS NULL OR id = :id::bigint)
      AND (:fasp_provider_id::bigint IS NULL OR fasp_provider_id = :fasp_provider_id::bigint)
      AND (:name::varchar IS NULL OR name = :name::varchar)
      AND (:enabled::boolean IS NULL OR enabled = :enabled::boolean)
    ORDER BY id ASC
  SQL

  FindByProviderNameVersion = one <<~SQL
    SELECT {columns} FROM fasp_capabilities
    WHERE fasp_provider_id = :fasp_provider_id AND name = :name AND version = :version
    LIMIT 1
  SQL

  Exists = value <<~SQL
    SELECT 1 AS present FROM fasp_capabilities
    WHERE fasp_provider_id = :fasp_provider_id
      AND (:name::varchar IS NULL OR name = :name::varchar)
      AND (:enabled::boolean IS NULL OR enabled = :enabled::boolean)
    LIMIT 1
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

  UpdateEnabledWhere = exec <<~SQL
    UPDATE fasp_capabilities
    SET enabled = :enabled, updated_at = :updated_at
    WHERE fasp_provider_id = :fasp_provider_id
      AND (:name::varchar IS NULL OR name = :name::varchar)
  SQL

  Delete = exec 'DELETE FROM fasp_capabilities WHERE id = :id'

  DeleteForProvider = exec 'DELETE FROM fasp_capabilities WHERE fasp_provider_id = :fasp_provider_id'

  DeleteForProviderExceptNames = exec <<~SQL
    DELETE FROM fasp_capabilities
    WHERE fasp_provider_id = :fasp_provider_id
      AND NOT (name = ANY(:names::varchar[]))
  SQL
end
