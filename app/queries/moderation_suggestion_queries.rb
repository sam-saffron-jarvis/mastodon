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

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM moderation_suggestions
    WHERE TRUE /*id*/ /*ids*/ /*state*/ /*states*/ /*action*/ /*actions*/ /*target_type*/ /*target_types*/
      /*target_key*/ /*target_keys*/ /*exclude_target_keys*/ /*exclude_ids*/
      /*moderation_subscription_id*/ /*moderation_subscription_null*/
      /*order_target_asc*/ /*order_id_asc*/ /*order_id_desc*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:state, 'AND state = :state')
    .optional(:states, 'AND state = ANY(:states::integer[])')
    .optional(:action, 'AND action = :action')
    .optional(:actions, 'AND action = ANY(:actions::integer[])')
    .optional(:target_type, 'AND target_type = :target_type')
    .optional(:target_types, 'AND target_type = ANY(:target_types::integer[])')
    .optional(:target_key, 'AND target_key = :target_key')
    .optional(:target_keys, 'AND target_key = ANY(:target_keys::text[])')
    .optional(:exclude_target_keys, 'AND NOT (target_key = ANY(:exclude_target_keys::text[]))')
    .optional(:exclude_ids, 'AND id <> ALL(:exclude_ids::bigint[])')
    .optional(:moderation_subscription_id, 'AND moderation_subscription_id = :moderation_subscription_id')
    .optional(:moderation_subscription_null, 'AND moderation_subscription_id IS NULL')
    .optional(:order_target_asc, 'ORDER BY target_type ASC, target_key ASC, id ASC')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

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
  DeleteByIds = exec 'DELETE FROM moderation_suggestions WHERE id = ANY(:ids::bigint[])'
  UpdateStateByIds = exec 'UPDATE moderation_suggestions SET state = :state WHERE id = ANY(:ids::bigint[])'
  UpdateSubscriptionByIds = exec 'UPDATE moderation_suggestions SET moderation_subscription_id = :moderation_subscription_id WHERE id = ANY(:ids::bigint[])'
end
