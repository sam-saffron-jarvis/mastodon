# frozen_string_literal: true

module ModerationSuggestionQueries
  extend Qsql::Queries

  COLUMNS = 'id, action, state, target_key, target_type, moderation_subscription_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM moderation_suggestions WHERE id = :id LIMIT 1"
  FindByTarget = one "SELECT #{COLUMNS} FROM moderation_suggestions WHERE target_type = :target_type AND target_key = :target_key AND action = :action LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM moderation_suggestions'

  fragment :review_rows, <<~SQL.squish
    SELECT #{COLUMNS.split(', ').map { |column| "s.#{column}" }.join(', ')}, to_jsonb(ms) AS subscription
    FROM moderation_suggestions s LEFT JOIN moderation_subscriptions ms ON ms.id = s.moderation_subscription_id
  SQL

  ReviewTargets = many <<~SQL
    {review_rows}
    WHERE EXISTS (
      SELECT 1 FROM moderation_suggestions pending
      WHERE pending.target_type = s.target_type AND pending.target_key = s.target_key
        AND pending.state = ANY(:pending_states::integer[])
    ) ORDER BY s.target_type ASC, s.target_key ASC, s.id ASC
  SQL

  PendingForTarget = many <<~SQL
    {review_rows}
    WHERE s.target_type = :target_type AND s.target_key = :target_key AND s.state = ANY(:pending_states::integer[])
    ORDER BY s.id ASC
  SQL

  Rows = many "SELECT #{COLUMNS} FROM moderation_suggestions ORDER BY id ASC"
  TargetIds = column <<~SQL
    SELECT id FROM moderation_suggestions WHERE target_type = :target_type AND target_key = :target_key ORDER BY id ASC
  SQL
  NewIds = column 'SELECT id FROM moderation_suggestions WHERE state = :state ORDER BY id ASC'
  OrphanIds = column 'SELECT id FROM moderation_suggestions WHERE moderation_subscription_id IS NULL'
  SubscriptionIds = column 'SELECT id FROM moderation_suggestions WHERE moderation_subscription_id = :moderation_subscription_id'
  ObsoleteSubscriptionIds = column <<~SQL
    SELECT id FROM moderation_suggestions
    WHERE moderation_subscription_id = :moderation_subscription_id AND target_type = :target_type AND action = :action
      AND NOT (target_key = ANY(:retained_keys::varchar[]))
  SQL

  Insert = one <<~SQL
    INSERT INTO moderation_suggestions (action, state, target_key, target_type, moderation_subscription_id, created_at, updated_at)
    VALUES (:action, :state, :target_key, :target_type, :moderation_subscription_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE moderation_suggestions SET action = :action, state = :state, target_key = :target_key,
      target_type = :target_type, moderation_subscription_id = :moderation_subscription_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Upsert = one <<~SQL
    INSERT INTO moderation_suggestions (action, state, target_key, target_type, moderation_subscription_id, created_at, updated_at)
    VALUES (:action, :state, :target_key, :target_type, :moderation_subscription_id, :created_at, :updated_at)
    ON CONFLICT (target_type, target_key, action)
    DO UPDATE SET moderation_subscription_id = EXCLUDED.moderation_subscription_id, updated_at = EXCLUDED.updated_at
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM moderation_suggestions WHERE id = :id'
  DeleteByIds = exec <<~SQL
    DELETE FROM moderation_suggestions
    WHERE id = ANY(:ids::bigint[]) AND moderation_subscription_id IS NOT DISTINCT FROM :subscription_id::bigint
  SQL
  UpdateStateByIds = exec <<~SQL
    UPDATE moderation_suggestions SET state = :state, updated_at = COALESCE(:updated_at, updated_at)
    WHERE id = ANY(:ids::bigint[]) AND (cardinality(:from_states::integer[]) = 0 OR state = ANY(:from_states::integer[]))
  SQL
  UpdateSubscriptionByIds = exec <<~SQL
    UPDATE moderation_suggestions SET moderation_subscription_id = NULL
    WHERE id = ANY(:ids::bigint[]) AND moderation_subscription_id = :subscription_id
  SQL
end
