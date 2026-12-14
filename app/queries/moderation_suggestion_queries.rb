# frozen_string_literal: true

module ModerationSuggestionQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, action, state, target_key, target_type, created_at, updated_at, moderation_subscription_id
  SQL

  fragment :where, <<~SQL.squish
    (cardinality(:target_types::integer[]) = 0 OR target_type = ANY(:target_types::integer[]))
    AND (cardinality(:target_keys::varchar[]) = 0 OR target_key = ANY(:target_keys::varchar[]))
    AND (cardinality(:excluded_target_keys::varchar[]) = 0 OR NOT (target_key = ANY(:excluded_target_keys::varchar[])))
    AND (cardinality(:actions::integer[]) = 0 OR action = ANY(:actions::integer[]))
    AND (cardinality(:states::integer[]) = 0 OR state = ANY(:states::integer[]))
    AND (cardinality(:excluded_states::integer[]) = 0 OR NOT (state = ANY(:excluded_states::integer[])))
    AND (:moderation_subscription_id::bigint IS NULL OR moderation_subscription_id = :moderation_subscription_id::bigint)
    AND (:moderation_subscription_null::boolean IS NOT TRUE OR moderation_subscription_id IS NULL)
    AND (cardinality(:excluded_ids::bigint[]) = 0 OR id <> ALL(:excluded_ids::bigint[]))
  SQL

  Find = one 'SELECT {columns} FROM moderation_suggestions WHERE id = :id LIMIT 1'

  Rows = many <<~SQL
    SELECT {columns} FROM moderation_suggestions
    WHERE {where}
    ORDER BY id ASC
  SQL

  Count = value <<~SQL
    SELECT COUNT(*) FROM moderation_suggestions WHERE {where}
  SQL

  Insert = one <<~SQL
    INSERT INTO moderation_suggestions
      (action, state, target_key, target_type, moderation_subscription_id, created_at, updated_at)
    VALUES (:action, :state, :target_key, :target_type, :moderation_subscription_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE moderation_suggestions
    SET action = :action, state = :state, target_key = :target_key,
        target_type = :target_type, moderation_subscription_id = :moderation_subscription_id,
        updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Upsert = exec <<~SQL
    INSERT INTO moderation_suggestions
      (action, state, target_key, target_type, moderation_subscription_id, created_at, updated_at)
    VALUES (:action, :state, :target_key, :target_type, :moderation_subscription_id, :created_at, :updated_at)
    ON CONFLICT (target_type, target_key, action)
    DO UPDATE SET moderation_subscription_id = EXCLUDED.moderation_subscription_id, updated_at = EXCLUDED.updated_at
  SQL

  Delete = exec 'DELETE FROM moderation_suggestions WHERE id = :id'

  DeleteWhere = exec <<~SQL
    DELETE FROM moderation_suggestions
    WHERE (cardinality(:target_types::integer[]) = 0 OR target_type = ANY(:target_types::integer[]))
      AND (cardinality(:target_keys::varchar[]) = 0 OR target_key = ANY(:target_keys::varchar[]))
      AND (cardinality(:excluded_target_keys::varchar[]) = 0 OR NOT (target_key = ANY(:excluded_target_keys::varchar[])))
      AND (cardinality(:actions::integer[]) = 0 OR action = ANY(:actions::integer[]))
      AND (cardinality(:states::integer[]) = 0 OR state = ANY(:states::integer[]))
      AND (cardinality(:excluded_states::integer[]) = 0 OR NOT (state = ANY(:excluded_states::integer[])))
      AND (:moderation_subscription_id::bigint IS NULL OR moderation_subscription_id = :moderation_subscription_id::bigint)
      AND (:moderation_subscription_null::boolean IS NOT TRUE OR moderation_subscription_id IS NULL)
      AND (cardinality(:excluded_ids::bigint[]) = 0 OR id <> ALL(:excluded_ids::bigint[]))
  SQL

  DeleteForSubscription = exec 'DELETE FROM moderation_suggestions WHERE moderation_subscription_id = :moderation_subscription_id'
end
