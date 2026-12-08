# frozen_string_literal: true

module NativeListQueries
  extend Qsql::Queries

  # Like the stock scope, do not impose a sort.
  Owned = many(<<~SQL.squish)
    SELECT l.* FROM lists l WHERE l.account_id = :account_id
  SQL

  OwnedById = one(<<~SQL.squish)
    SELECT l.* FROM lists l WHERE l.account_id = :account_id AND l.id = :id
  SQL
end
