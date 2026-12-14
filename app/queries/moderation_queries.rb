# frozen_string_literal: true

module AccountModerationNoteQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(n) AS attributes FROM account_moderation_notes n WHERE n.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(n) AS attributes FROM account_moderation_notes n
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*target_account_id*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND n.id = :id')
    .optional(:ids, 'AND n.id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND n.account_id = :account_id')
    .optional(:target_account_id, 'AND n.target_account_id = :target_account_id')
    .optional(:chronological, order: 'ORDER BY n.id ASC')
    .optional(:recent, order: 'ORDER BY n.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO account_moderation_notes (content, created_at, updated_at, account_id, target_account_id)
    VALUES (:content, :created_at, :updated_at, :account_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO account_moderation_notes (id, content, created_at, updated_at, account_id, target_account_id)
    VALUES (:id, :content, :created_at, :updated_at, :account_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE account_moderation_notes SET content = :content, updated_at = :updated_at,
      account_id = :account_id, target_account_id = :target_account_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_moderation_notes WHERE id = :id'
  DeleteWhere = exec 'DELETE FROM account_moderation_notes WHERE TRUE /*account_id*/ /*target_account_id*/'
  DeleteWhere.optional(:account_id, 'AND account_id = :account_id')
    .optional(:target_account_id, 'AND target_account_id = ANY(:target_account_ids::bigint[])')
end

module AccountWarningQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(w) AS attributes FROM account_warnings w WHERE w.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(w) AS attributes FROM account_warnings w
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*target_account_id*/ /*report_id*/ /*custom*/
      /*recent*/ /*created_at_gte*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND w.id = :id')
    .optional(:ids, 'AND w.id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND w.account_id = :account_id')
    .optional(:target_account_id, 'AND w.target_account_id = :target_account_id')
    .optional(:report_id, 'AND w.report_id = :report_id')
    .optional(:custom, "AND w.text <> ''")
    .optional(:recent, 'AND w.created_at >= :since')
    .optional(:created_at_gte, 'AND w.created_at >= :since')
    .optional(:latest, order: 'ORDER BY w.id DESC')
    .optional(:chronological, order: 'ORDER BY w.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO account_warnings (action, include_rule_violations, overruled_at, status_ids, text, created_at, updated_at, account_id, report_id, target_account_id)
    VALUES (:action_value, :include_rule_violations, :overruled_at, :status_ids::varchar[], :text, :created_at, :updated_at, :account_id, :report_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO account_warnings (id, action, include_rule_violations, overruled_at, status_ids, text, created_at, updated_at, account_id, report_id, target_account_id)
    VALUES (:id, :action_value, :include_rule_violations, :overruled_at, :status_ids::varchar[], :text, :created_at, :updated_at, :account_id, :report_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE account_warnings SET action = :action_value, include_rule_violations = :include_rule_violations,
      overruled_at = :overruled_at, status_ids = :status_ids::varchar[], text = :text,
      updated_at = :updated_at, account_id = :account_id, report_id = :report_id, target_account_id = :target_account_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_warnings WHERE id = :id'
end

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
  InsertAll = one <<~SQL
    INSERT INTO severed_relationships (direction, languages, notify, show_reblogs, created_at, updated_at, local_account_id, relationship_severance_event_id, remote_account_id)
    SELECT (r->>'direction')::integer, ARRAY(SELECT jsonb_array_elements_text(r->'languages')),
           (r->>'notify')::boolean, (r->>'show_reblogs')::boolean, :now, :now,
           (r->>'local_account_id')::bigint, (r->>'relationship_severance_event_id')::bigint,
           (r->>'remote_account_id')::bigint
    FROM jsonb_array_elements(:rows::jsonb) AS r
    RETURNING id
  SQL
  Delete = exec 'DELETE FROM severed_relationships WHERE id = :id'
  DeleteWhere = exec 'DELETE FROM severed_relationships WHERE TRUE /*local_account_id*/ /*remote_account_id*/'
  DeleteWhere.optional(:local_account_id, 'AND local_account_id = :local_account_id')
    .optional(:remote_account_id, 'AND remote_account_id = :remote_account_id')
end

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
