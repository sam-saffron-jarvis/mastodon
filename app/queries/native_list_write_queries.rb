# frozen_string_literal: true

module NativeListWriteQueries
  extend Qsql::Queries

  fragment :owned_list, 'id = :list_id AND account_id = :account_id'

  InsertList = one <<~SQL
    INSERT INTO lists (account_id, title, replies_policy, exclusive, created_at, updated_at)
    VALUES (:account_id, :title, :replies_policy, :exclusive, :now, :now)
    RETURNING *
  SQL

  UpdateList = value <<~SQL
    UPDATE lists
    SET updated_at = :now /*title*/ /*replies_policy*/ /*exclusive*/
    WHERE {owned_list}
    RETURNING id
  SQL
  UpdateList.optional(:title, ', title = :title')
            .optional(:replies_policy, ', replies_policy = :replies_policy')
            .optional(:exclusive, ', exclusive = :exclusive')

  LockList = value <<~SQL
    SELECT id FROM lists WHERE {owned_list} FOR UPDATE
  SQL

  HasMembers = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM list_accounts WHERE list_id = :list_id)
  SQL

  DeleteList = exec <<~SQL
    DELETE FROM lists WHERE {owned_list}
  SQL
end
