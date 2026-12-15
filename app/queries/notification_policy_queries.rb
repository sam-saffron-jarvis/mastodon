# frozen_string_literal: true

# Every remaining statement against notification_policies. The
# NotificationPolicy ActiveRecord model is retired; this module is the only
# application-level SQL surface for the table.
module NotificationPolicyQueries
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

  Update = one <<~SQL
    UPDATE notification_policies
    SET for_bots = :for_bots, for_limited_accounts = :for_limited_accounts,
        for_new_accounts = :for_new_accounts, for_not_followers = :for_not_followers,
        for_not_following = :for_not_following, for_private_mentions = :for_private_mentions,
        updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM notification_policies WHERE id = :id'
end
