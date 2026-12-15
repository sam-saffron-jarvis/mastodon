# frozen_string_literal: true

module ModerationSubscriptionAdvisoryQueries
  extend Qsql::Queries

  fragment :columns, 'a.id, a.action, a.target_key, a.target_type, a.created_at, a.updated_at, a.moderation_subscription_id'

  Find = one 'SELECT {columns} FROM moderation_subscription_advisories a WHERE a.id = :id LIMIT 1'

  CountForSubscription = value <<~SQL
    SELECT COUNT(*) FROM moderation_subscription_advisories WHERE moderation_subscription_id = :subscription_id
  SQL

  AdminPage = many <<~SQL
    SELECT {columns} FROM moderation_subscription_advisories a
    WHERE a.moderation_subscription_id = :subscription_id
    ORDER BY a.id LIMIT :limit OFFSET :offset
  SQL

  ApplicationPage = many <<~SQL
    SELECT {columns}, EXISTS (
      SELECT 1 FROM moderation_subscription_advisories competing
      JOIN moderation_subscriptions other ON other.id = competing.moderation_subscription_id
      WHERE competing.target_type = a.target_type AND competing.target_key = a.target_key
        AND competing.action <> a.action AND competing.moderation_subscription_id <> a.moderation_subscription_id
        AND (owner.priority IS NULL OR other.priority <= owner.priority)
    ) AS conflicting
    FROM moderation_subscription_advisories a
    JOIN moderation_subscriptions owner ON owner.id = a.moderation_subscription_id
    WHERE a.moderation_subscription_id = :subscription_id AND a.action = ANY(:actions::integer[])
      AND NOT EXISTS (
        SELECT 1 FROM moderation_subscription_advisories newer
        JOIN moderation_subscriptions other ON other.id = newer.moderation_subscription_id
        WHERE newer.target_type = a.target_type AND newer.target_key = a.target_key AND newer.action = a.action
          AND (owner.priority IS NULL OR other.priority < owner.priority)
      )
      /*after*/
    ORDER BY a.id LIMIT :limit
  SQL
  ApplicationPage.optional(:after, 'AND a.id > :after_id')

  DomainActions = many <<~SQL
    SELECT target_key, action FROM moderation_subscription_advisories
    WHERE moderation_subscription_id = :subscription_id AND target_type = :target_type AND action IN (0, 1, 2)
    ORDER BY id
  SQL

  ForReviewTargets = many <<~SQL
    SELECT {columns}, to_jsonb(ms) AS subscription
    FROM moderation_subscription_advisories a
    JOIN moderation_subscriptions ms ON ms.id = a.moderation_subscription_id
    JOIN unnest(:target_types::integer[], :target_keys::varchar[]) AS targets(target_type, target_key)
      ON targets.target_type = a.target_type AND targets.target_key = a.target_key
    ORDER BY ms.priority ASC, a.id ASC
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

  # Only synchronization may prune missing pairs for this subscription/type.
  DeleteWhere = exec <<~SQL
    DELETE FROM moderation_subscription_advisories
    WHERE moderation_subscription_id = :subscription_id AND target_type = :target_type
      AND target_key <> ALL(:retained_keys::varchar[])
  SQL

  DeleteForSubscription = exec 'DELETE FROM moderation_subscription_advisories WHERE moderation_subscription_id = :moderation_subscription_id'
end
