# frozen_string_literal: true

module Admin
  module ActionLogQueries
    extend Qsql::Queries

    COLUMNS = 'id, account_id, action, human_identifier, permalink, recorded_changes, recorded_changes_format, route_param, target_type, target_id, moderation_subscription_id, created_at, updated_at'

    Find = one "SELECT #{COLUMNS} FROM admin_action_logs WHERE id = :id LIMIT 1"
    ByAccountId = many "SELECT #{COLUMNS} FROM admin_action_logs WHERE account_id = :account_id ORDER BY id DESC"
    AccountIds = column 'SELECT DISTINCT account_id FROM admin_action_logs'
    Count = value 'SELECT COUNT(*) FROM admin_action_logs'

    Collection = many <<~SQL
      SELECT #{COLUMNS} FROM admin_action_logs
      WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*target_type*/ /*target_types*/ /*target_id*/ /*action*/
        /*human_identifier*/ /*moderation_subscription_id*/ /*moderation_subscription_not_null*/ /*exclude_ids*/
      /*order_id_desc*/ /*order_id_asc*/ /*limit*/
    SQL
    Collection.optional(:id, 'AND id = :id')
      .optional(:ids, 'AND id = ANY(:ids::bigint[])')
      .optional(:account_id, 'AND account_id = :account_id')
      .optional(:target_type, 'AND target_type = :target_type')
      .optional(:target_types, 'AND target_type = ANY(:target_types::text[])')
      .optional(:target_id, 'AND target_id = :target_id')
      .optional(:action, 'AND action = :action')
      .optional(:human_identifier, 'AND human_identifier = :human_identifier')
      .optional(:moderation_subscription_id, 'AND moderation_subscription_id = :moderation_subscription_id')
      .optional(:moderation_subscription_not_null, 'AND moderation_subscription_id IS NOT NULL')
      .optional(:exclude_ids, 'AND id <> ALL(:exclude_ids::bigint[])')
      .optional(:order_id_desc, 'ORDER BY id DESC')
      .optional(:order_id_asc, 'ORDER BY id ASC')
      .optional(:limit, 'LIMIT :limit')

    Insert = one <<~SQL
      INSERT INTO admin_action_logs (account_id, action, human_identifier, permalink, recorded_changes, recorded_changes_format,
                                     route_param, target_type, target_id, moderation_subscription_id, created_at, updated_at)
      VALUES (:account_id, :action, :human_identifier, :permalink, CAST(:recorded_changes AS jsonb), :recorded_changes_format,
              :route_param, :target_type, :target_id, :moderation_subscription_id, :created_at, :updated_at)
      RETURNING #{COLUMNS}
    SQL

    Delete = exec 'DELETE FROM admin_action_logs WHERE id = :id'
    DeleteByAccountId = exec 'DELETE FROM admin_action_logs WHERE account_id = :account_id'
  end
end
