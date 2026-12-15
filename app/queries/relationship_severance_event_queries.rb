# frozen_string_literal: true

module RelationshipSeveranceEventQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(e) AS attributes FROM relationship_severance_events e WHERE e.id = :id LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO relationship_severance_events (purged, target_name, type, created_at, updated_at)
    VALUES (:purged, :target_name, :type_value, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO relationship_severance_events (id, purged, target_name, type, created_at, updated_at)
    VALUES (:id, :purged, :target_name, :type_value, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE relationship_severance_events SET purged = :purged, target_name = :target_name,
      type = :type_value, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  # Domain purge originally used update_all: do not touch updated_at.
  MarkDomainPurged = exec <<~SQL
    UPDATE relationship_severance_events SET purged = TRUE
    WHERE target_name = :domain AND type = ANY(:types::integer[])
  SQL

  Delete = exec 'DELETE FROM relationship_severance_events WHERE id = :id'
end
