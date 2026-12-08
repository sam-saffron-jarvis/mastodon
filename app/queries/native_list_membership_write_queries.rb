# frozen_string_literal: true

module NativeListMembershipWriteQueries
  extend Qsql::Queries

  fragment :active_membership, <<~SQL
    l.id = :list_id AND l.account_id = :account_id AND la.list_id = l.id
    AND la.account_id = :member_id AND la.follow_id IS NOT NULL AND la.follow_request_id IS NULL
  SQL

  InsertMembership = value <<~SQL
    INSERT INTO list_accounts (list_id, account_id, follow_id)
    SELECT l.id, f.target_account_id, f.id
    FROM lists l JOIN follows f ON f.account_id = l.account_id
    WHERE l.id = :list_id AND l.account_id = :account_id
      AND f.target_account_id = :member_id AND f.id = :follow_id
    ON CONFLICT (account_id, list_id) DO NOTHING
    RETURNING id
  SQL

  LockMembership = value <<~SQL
    SELECT la.id FROM list_accounts la JOIN lists l ON l.id = la.list_id
    WHERE {active_membership} FOR UPDATE OF la
  SQL

  DeleteMembership = exec <<~SQL
    DELETE FROM list_accounts la USING lists l
    WHERE {active_membership} AND la.id = :membership_id
  SQL
end
