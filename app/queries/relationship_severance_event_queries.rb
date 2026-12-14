module RelationshipSeveranceEventQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(e) AS attributes FROM relationship_severance_events e WHERE e.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(e) AS attributes FROM relationship_severance_events e
    WHERE TRUE /*id*/ /*ids*/ /*about_account*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND e.id = :id')
    .optional(:ids, 'AND e.id = ANY(:ids::bigint[])')
    .optional(:about_account, 'AND EXISTS (SELECT 1 FROM severed_relationships s WHERE s.relationship_severance_event_id = e.id AND (s.local_account_id = :account_id OR s.remote_account_id = :account_id))')
    .optional(:chronological, order: 'ORDER BY e.id ASC')
    .optional(:latest, order: 'ORDER BY e.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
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
  Delete = exec 'DELETE FROM relationship_severance_events WHERE id = :id'
end
