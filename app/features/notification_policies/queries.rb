# frozen_string_literal: true

module NotificationPolicies
  module Queries
    extend Qsql::Queries

    fragment :columns, <<~SQL
      id, account_id, for_bots, for_limited_accounts, for_new_accounts,
      for_not_followers, for_not_following, for_private_mentions, created_at, updated_at
    SQL

    Count = value 'SELECT count(*) FROM notification_policies'

    FindByAccount = one 'SELECT {columns} FROM notification_policies WHERE account_id = :account_id LIMIT 1'

    Find = one 'SELECT {columns} FROM notification_policies WHERE id = :id LIMIT 1'

    Insert = one <<~SQL
      INSERT INTO notification_policies
        (account_id, for_bots, for_limited_accounts, for_new_accounts, for_not_followers,
         for_not_following, for_private_mentions, created_at, updated_at)
      VALUES
        (:account_id, :for_bots, :for_limited_accounts, :for_new_accounts, :for_not_followers,
         :for_not_following, :for_private_mentions, :created_at, :updated_at)
      RETURNING {columns}
    SQL

    # A request changes only the enum values assigned on its own snapshot.
    # An omitted field must keep the value from any concurrent writer.
    Update = exec <<~SQL
      UPDATE notification_policies
      SET for_bots = CASE WHEN 'for_bots' = ANY(:changed::text[]) THEN :for_bots::integer ELSE for_bots END,
          for_limited_accounts = CASE WHEN 'for_limited_accounts' = ANY(:changed::text[]) THEN :for_limited_accounts::integer ELSE for_limited_accounts END,
          for_new_accounts = CASE WHEN 'for_new_accounts' = ANY(:changed::text[]) THEN :for_new_accounts::integer ELSE for_new_accounts END,
          for_not_followers = CASE WHEN 'for_not_followers' = ANY(:changed::text[]) THEN :for_not_followers::integer ELSE for_not_followers END,
          for_not_following = CASE WHEN 'for_not_following' = ANY(:changed::text[]) THEN :for_not_following::integer ELSE for_not_following END,
          for_private_mentions = CASE WHEN 'for_private_mentions' = ANY(:changed::text[]) THEN :for_private_mentions::integer ELSE for_private_mentions END,
          updated_at = :updated_at
      WHERE id = :id AND account_id = :account_id
    SQL

    Delete = exec 'DELETE FROM notification_policies WHERE id = :id'

    # Stock applies LIMIT to the single aggregate row, not to the input requests.
    Summary = one(<<~SQL)
      SELECT count(*) AS pending_requests_count,
             coalesce(sum(r.notifications_count), 0)::bigint AS pending_notifications_count
      FROM notification_requests r
      JOIN accounts a ON a.id = r.from_account_id
      WHERE r.account_id = :account_id
        AND a.requested_deletion_at IS NULL
        AND a.suspended_at IS NULL
    SQL
  end
end
