# frozen_string_literal: true

module NativeListMembershipWriteQueries
  extend Qsql::Queries

  InsertMembership = value <<~SQL
    INSERT INTO list_accounts (list_id, account_id, follow_id)
    SELECT l.id, f.target_account_id, f.id
    FROM lists l JOIN follows f ON f.account_id = l.account_id
    WHERE l.id = :list_id AND l.account_id = :account_id
      AND f.target_account_id = :member_id AND f.id = :follow_id
    ON CONFLICT (account_id, list_id) DO NOTHING
    RETURNING id
  SQL
end
