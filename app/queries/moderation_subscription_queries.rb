# frozen_string_literal: true

module ModerationSubscriptionQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, apply_automatically, last_synced_at, list_action, name,
    override_unattributed, preserve_relationships, priority,
    retract_automatically, type, url, created_at, updated_at
  SQL

  Find = one 'SELECT {columns} FROM moderation_subscriptions WHERE id = :id LIMIT 1'

  ForAuditEntries = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT {columns} FROM moderation_subscriptions WHERE id = ANY(:ids::bigint[])
  SQL

  Count = value 'SELECT COUNT(*) FROM moderation_subscriptions'

  AdminIndex = many 'SELECT {columns} FROM moderation_subscriptions ORDER BY priority ASC NULLS FIRST, id ASC'
  ApplicationOrder = many 'SELECT {columns} FROM moderation_subscriptions ORDER BY priority DESC NULLS LAST, id DESC'
  SynchronizationOrder = many 'SELECT {columns} FROM moderation_subscriptions ORDER BY id ASC'

  Insert = one <<~SQL
    INSERT INTO moderation_subscriptions
      (apply_automatically, last_synced_at, list_action, name, override_unattributed,
       preserve_relationships, priority, retract_automatically, type, url, created_at, updated_at)
    VALUES
      (:apply_automatically, :last_synced_at, :list_action, :name, :override_unattributed,
       :preserve_relationships, :priority, :retract_automatically, :type, :url, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE moderation_subscriptions
    SET apply_automatically = :apply_automatically, last_synced_at = :last_synced_at,
        list_action = :list_action, name = :name, override_unattributed = :override_unattributed,
        preserve_relationships = :preserve_relationships, priority = :priority,
        retract_automatically = :retract_automatically, type = :type, url = :url,
        updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Touch = exec 'UPDATE moderation_subscriptions SET last_synced_at = :now, updated_at = :now WHERE id = :id'

  Delete = exec 'DELETE FROM moderation_subscriptions WHERE id = :id'
end
