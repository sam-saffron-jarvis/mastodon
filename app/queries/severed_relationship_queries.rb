module SeveredRelationshipQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(s) AS attributes FROM severed_relationships s WHERE s.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM severed_relationships s
    WHERE TRUE /*id*/ /*ids*/ /*local_account_id*/ /*remote_account_id*/ /*event_id*/
      /*active*/ /*passive*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND s.id = :id')
    .optional(:ids, 'AND s.id = ANY(:ids::bigint[])')
    .optional(:local_account_id, 'AND s.local_account_id = :local_account_id')
    .optional(:remote_account_id, 'AND s.remote_account_id = :remote_account_id')
    .optional(:event_id, 'AND s.relationship_severance_event_id = :relationship_severance_event_id')
    .optional(:active, 'AND s.direction = 1')
    .optional(:passive, 'AND s.direction = 0')
    .optional(:latest, order: 'ORDER BY s.id DESC')
    .optional(:chronological, order: 'ORDER BY s.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO severed_relationships (direction, languages, notify, show_reblogs, created_at, updated_at, local_account_id, relationship_severance_event_id, remote_account_id)
    VALUES (:direction_value, :languages::varchar[], :notify, :show_reblogs, :created_at, :updated_at, :local_account_id, :relationship_severance_event_id, :remote_account_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO severed_relationships (id, direction, languages, notify, show_reblogs, created_at, updated_at, local_account_id, relationship_severance_event_id, remote_account_id)
    VALUES (:id, :direction_value, :languages::varchar[], :notify, :show_reblogs, :created_at, :updated_at, :local_account_id, :relationship_severance_event_id, :remote_account_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE severed_relationships SET direction = :direction_value, languages = :languages::varchar[],
      notify = :notify, show_reblogs = :show_reblogs, updated_at = :updated_at,
      local_account_id = :local_account_id, relationship_severance_event_id = :relationship_severance_event_id,
      remote_account_id = :remote_account_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  InsertAll = column <<~SQL
    INSERT INTO severed_relationships (direction, languages, notify, show_reblogs, created_at, updated_at, local_account_id, relationship_severance_event_id, remote_account_id)
    SELECT (r->>'direction')::integer, ARRAY(SELECT jsonb_array_elements_text(r->'languages')),
           (r->>'notify')::boolean, (r->>'show_reblogs')::boolean, :now, :now,
           (r->>'local_account_id')::bigint, (r->>'relationship_severance_event_id')::bigint,
           (r->>'remote_account_id')::bigint
    FROM jsonb_array_elements(:rows::text::jsonb) AS r
    RETURNING id
  SQL
  Delete = exec 'DELETE FROM severed_relationships WHERE id = :id'
  DeleteWhere = exec 'DELETE FROM severed_relationships WHERE TRUE /*local_account_id*/ /*remote_account_id*/'
  DeleteWhere.optional(:local_account_id, 'AND local_account_id = :local_account_id')
    .optional(:remote_account_id, 'AND remote_account_id = :remote_account_id')
end
