module AccountRelationshipSeveranceEventQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(e) AS attributes FROM account_relationship_severance_events e WHERE e.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(e) AS attributes FROM account_relationship_severance_events e
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*event_id*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND e.id = :id')
    .optional(:ids, 'AND e.id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND e.account_id = :account_id')
    .optional(:event_id, 'AND e.relationship_severance_event_id = :relationship_severance_event_id')
    .optional(:latest, order: 'ORDER BY e.id DESC')
    .optional(:chronological, order: 'ORDER BY e.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO account_relationship_severance_events (followers_count, following_count, created_at, updated_at, account_id, relationship_severance_event_id)
    VALUES (:followers_count, :following_count, :created_at, :updated_at, :account_id, :relationship_severance_event_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO account_relationship_severance_events (id, followers_count, following_count, created_at, updated_at, account_id, relationship_severance_event_id)
    VALUES (:id, :followers_count, :following_count, :created_at, :updated_at, :account_id, :relationship_severance_event_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE account_relationship_severance_events SET followers_count = :followers_count,
      following_count = :following_count, updated_at = :updated_at, account_id = :account_id,
      relationship_severance_event_id = :relationship_severance_event_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_relationship_severance_events WHERE id = :id'
end
