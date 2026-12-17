# frozen_string_literal: true

module SeveredRelationshipQueries
  extend Qsql::Queries

  ForLocalAccount = many 'SELECT to_jsonb(s) AS attributes FROM severed_relationships s WHERE s.local_account_id = :local_account_id'
  ForEvent = many 'SELECT to_jsonb(s) AS attributes FROM severed_relationships s WHERE s.relationship_severance_event_id = :relationship_severance_event_id'
  LocalAccountRows = column 'SELECT id FROM severed_relationships WHERE local_account_id = :account_id ORDER BY id'
  RemoteAccountRows = column 'SELECT id FROM severed_relationships WHERE remote_account_id = :account_id ORDER BY id'

  ReassignLocalAccount = exec <<~SQL
    UPDATE severed_relationships SET local_account_id = :new_account_id, updated_at = :now
    WHERE id = :id AND local_account_id = :old_account_id
  SQL

  ReassignRemoteAccount = exec <<~SQL
    UPDATE severed_relationships SET remote_account_id = :new_account_id, updated_at = :now
    WHERE id = :id AND remote_account_id = :old_account_id
  SQL

  ExportForAccount = many <<~SQL
    SELECT a.username, a.domain, s.show_reblogs, s.notify, to_jsonb(s.languages) AS languages
    FROM severed_relationships s
    JOIN accounts a ON a.id = s.remote_account_id
    WHERE s.local_account_id = :local_account_id AND s.relationship_severance_event_id = :relationship_severance_event_id
      AND s.direction = :direction
    ORDER BY s.id DESC
  SQL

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
    SELECT (r->>'direction')::integer,
           CASE WHEN jsonb_typeof(r->'languages') = 'array' THEN ARRAY(SELECT jsonb_array_elements_text(r->'languages')) END,
           (r->>'notify')::boolean, (r->>'show_reblogs')::boolean, :now, :now,
           (r->>'local_account_id')::bigint, (r->>'relationship_severance_event_id')::bigint,
           (r->>'remote_account_id')::bigint
    FROM jsonb_array_elements(:rows::text::jsonb) AS r
    ON CONFLICT (relationship_severance_event_id, local_account_id, direction, remote_account_id) DO NOTHING
    RETURNING id
  SQL
  Delete = exec 'DELETE FROM severed_relationships WHERE id = :id'
end
