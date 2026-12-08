# frozen_string_literal: true

module NativeListWriteQueries
  extend Qsql::Queries

  InsertList = one <<~SQL
    INSERT INTO lists (account_id, title, replies_policy, exclusive, created_at, updated_at)
    VALUES (:account_id, :title, :replies_policy, :exclusive, :now, :now)
    RETURNING *
  SQL
end
