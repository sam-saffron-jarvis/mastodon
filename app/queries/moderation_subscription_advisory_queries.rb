# frozen_string_literal: true

module ModerationSubscriptionAdvisoryQueries
  extend Qsql::Queries

  fragment :columns, 'a.id, a.action, a.target_key, a.target_type, a.created_at, a.updated_at, a.moderation_subscription_id'

  fragment :where, <<~SQL.squish
    (cardinality(:target_types::integer[]) = 0 OR a.target_type = ANY(:target_types::integer[]))
    AND (cardinality(:target_keys::varchar[]) = 0 OR a.target_key = ANY(:target_keys::varchar[]))
    AND (cardinality(:actions::integer[]) = 0 OR a.action = ANY(:actions::integer[]))
    AND (:moderation_subscription_id::bigint IS NULL OR a.moderation_subscription_id = :moderation_subscription_id::bigint)
    AND (:exclude_subscription_id::bigint IS NULL OR a.moderation_subscription_id <> :exclude_subscription_id::bigint)
    AND (cardinality(:excluded_target_keys::varchar[]) = 0 OR NOT (a.target_key = ANY(:excluded_target_keys::varchar[])))
    AND (cardinality(:excluded_actions::integer[]) = 0 OR NOT (a.action = ANY(:excluded_actions::integer[])))
    AND (:priority_lte::integer IS NULL OR ms.priority <= :priority_lte::integer)
    AND (:priority_lt::integer IS NULL OR ms.priority < :priority_lt::integer)
  SQL

  Find = one 'SELECT {columns} FROM moderation_subscription_advisories a WHERE a.id = :id LIMIT 1'

  Rows = many <<~SQL
    SELECT {columns}
    FROM moderation_subscription_advisories a
    LEFT JOIN moderation_subscriptions ms ON ms.id = a.moderation_subscription_id
    WHERE {where}
    ORDER BY ms.priority ASC NULLS LAST, a.id ASC
  SQL

  ForReviewTargets = many <<~SQL
    SELECT {columns}, to_jsonb(ms) AS subscription
    FROM moderation_subscription_advisories a
    JOIN moderation_subscriptions ms ON ms.id = a.moderation_subscription_id
    JOIN unnest(:target_types::integer[], :target_keys::varchar[]) AS targets(target_type, target_key)
      ON targets.target_type = a.target_type AND targets.target_key = a.target_key
    ORDER BY ms.priority ASC, a.id ASC
  SQL

  Exists = value <<~SQL
    SELECT 1 AS present
    FROM moderation_subscription_advisories a
    LEFT JOIN moderation_subscriptions ms ON ms.id = a.moderation_subscription_id
    WHERE {where}
    LIMIT 1
  SQL

  Count = value <<~SQL
    SELECT COUNT(*)
    FROM moderation_subscription_advisories a
    LEFT JOIN moderation_subscriptions ms ON ms.id = a.moderation_subscription_id
    WHERE {where}
  SQL

  Insert = one <<~SQL
    INSERT INTO moderation_subscription_advisories
      (action, target_key, target_type, moderation_subscription_id, created_at, updated_at)
    VALUES (:action, :target_key, :target_type, :moderation_subscription_id, :created_at, :updated_at)
    RETURNING id, action, target_key, target_type, created_at, updated_at, moderation_subscription_id
  SQL

  Upsert = exec <<~SQL
    INSERT INTO moderation_subscription_advisories
      (action, target_key, target_type, moderation_subscription_id, created_at, updated_at)
    VALUES (:action, :target_key, :target_type, :moderation_subscription_id, :created_at, :updated_at)
    ON CONFLICT (target_type, target_key, moderation_subscription_id)
    DO UPDATE SET action = EXCLUDED.action, updated_at = EXCLUDED.updated_at
  SQL

  Delete = exec 'DELETE FROM moderation_subscription_advisories WHERE id = :id'

  DeleteWhere = exec <<~SQL
    DELETE FROM moderation_subscription_advisories a
    WHERE (cardinality(:target_types::integer[]) = 0 OR a.target_type = ANY(:target_types::integer[]))
      AND (cardinality(:target_keys::varchar[]) = 0 OR a.target_key = ANY(:target_keys::varchar[]))
      AND (cardinality(:actions::integer[]) = 0 OR a.action = ANY(:actions::integer[]))
      AND (:moderation_subscription_id::bigint IS NULL OR a.moderation_subscription_id = :moderation_subscription_id::bigint)
      AND (:exclude_subscription_id::bigint IS NULL OR a.moderation_subscription_id <> :exclude_subscription_id::bigint)
      AND (cardinality(:excluded_target_keys::varchar[]) = 0 OR NOT (a.target_key = ANY(:excluded_target_keys::varchar[])))
      AND (cardinality(:excluded_actions::integer[]) = 0 OR NOT (a.action = ANY(:excluded_actions::integer[])))
      AND (:priority_lte::integer IS NULL OR EXISTS (
        SELECT 1 FROM moderation_subscriptions ms
        WHERE ms.id = a.moderation_subscription_id AND ms.priority <= :priority_lte::integer
      ))
      AND (:priority_lt::integer IS NULL OR EXISTS (
        SELECT 1 FROM moderation_subscriptions ms
        WHERE ms.id = a.moderation_subscription_id AND ms.priority < :priority_lt::integer
      ))
  SQL

  DeleteForSubscription = exec 'DELETE FROM moderation_subscription_advisories WHERE moderation_subscription_id = :moderation_subscription_id'
end
