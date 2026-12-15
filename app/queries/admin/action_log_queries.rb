# frozen_string_literal: true

module Admin
  module ActionLogQueries
    extend Qsql::Queries

    COLUMNS = 'id, account_id, action, human_identifier, permalink, recorded_changes, recorded_changes_format, route_param, target_type, target_id, moderation_subscription_id, created_at, updated_at'

    Find = one "SELECT #{COLUMNS} FROM admin_action_logs WHERE id = :id LIMIT 1"
    Latest = one "SELECT #{COLUMNS} FROM admin_action_logs ORDER BY id DESC LIMIT 1"
    Rows = many "SELECT #{COLUMNS} FROM admin_action_logs ORDER BY id DESC"
    LatestForTarget = one <<~SQL
      SELECT #{COLUMNS} FROM admin_action_logs
      WHERE target_type = :target_type AND target_id = :target_id ORDER BY id DESC LIMIT 1
    SQL
    Count = value 'SELECT COUNT(*) FROM admin_action_logs'
    CountMatching = value 'SELECT COUNT(*) FROM admin_action_logs WHERE TRUE /*matching_action*/ /*specific_target*/'
    CountMatching.optional(:matching_action, 'AND action = :action')
      .optional(:specific_target, 'AND target_type = :target_type AND target_id = :target_id')

    fragment :actors, <<~SQL.squish
      FROM accounts a WHERE EXISTS (SELECT 1 FROM admin_action_logs l WHERE l.account_id = a.id)
      ORDER BY a.username ASC, a.id DESC
    SQL

    Actors = many 'SELECT a.id, a.username {actors}'
    ActorAccounts = many "SELECT to_jsonb(a) - 'private_key' AS account_attributes {actors}"

    fragment :review_filter, <<~SQL.squish
      FROM admin_action_logs WHERE TRUE /*by_actor*/ /*by_action_type*/ /*about_account*/
        /*about_domain*/ /*about_tag*/ /*from_subscription*/
    SQL

    ReviewCount = value 'SELECT COUNT(*) {review_filter}'
    ReviewPage = many "SELECT #{COLUMNS} {review_filter} ORDER BY id DESC LIMIT :limit /*offset*/"
    [ReviewCount, ReviewPage].each do |query|
      query.optional(:by_actor, 'AND account_id = :account_id')
        .optional(:by_action_type, 'AND action = :action AND target_type = :action_target_type')
        .optional(:about_account, <<~SQL.squish)
          AND ((target_type = 'Account' AND target_id = :target_account_id)
            OR (target_type = 'User' AND target_id IN (SELECT id FROM users WHERE account_id = :target_account_id)))
        SQL
        .optional(:about_domain, 'AND human_identifier = :domain AND target_type = ANY(:domain_target_types::text[])')
        .optional(:about_tag, 'AND human_identifier = :tag')
        .optional(:from_subscription, 'AND moderation_subscription_id IS NOT NULL')
    end
    ReviewPage.optional(:offset, 'OFFSET :offset')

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
