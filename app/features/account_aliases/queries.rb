# frozen_string_literal: true

module AccountAliases::Queries
  extend Qsql::Queries

  PURGE_BATCH_SIZE = 1_000
  fragment :purge_batch_size, PURGE_BATCH_SIZE.to_s

  ForAccount = many <<~SQL.squish
    SELECT id, acct FROM account_aliases WHERE account_id = :account_id ORDER BY id DESC
  SQL

  Find = one <<~SQL.squish
    SELECT id, uri FROM account_aliases WHERE account_id = :account_id AND id = :id LIMIT 1
  SQL

  Exists = value <<~SQL.squish
    SELECT 1 AS one FROM account_aliases WHERE account_id = :account_id AND uri = :uri LIMIT 1
  SQL

  CountForUri = value <<~SQL.squish
    SELECT count(*) FROM account_aliases WHERE account_id = :account_id AND uri = :uri
  SQL

  Insert = value <<~SQL.squish
    INSERT INTO account_aliases (account_id, acct, created_at, updated_at, uri)
    VALUES (:account_id, :acct, :now, :now, :uri) RETURNING id
  SQL

  Delete = exec 'DELETE FROM account_aliases WHERE account_id = :account_id AND id = :id'

  # Dependent destroy loads the association without an ORDER BY.
  ForDestroy = many 'SELECT id, uri FROM account_aliases WHERE account_id = :account_id'

  PurgeIds = column(<<~SQL.squish)
    SELECT id FROM account_aliases
    WHERE account_id = :account_id
    /*after*/
    ORDER BY id ASC LIMIT {purge_batch_size}
  SQL
  PurgeIds.optional(:after, 'AND id > :after_id')

  PurgeBatch = exec <<~SQL.squish
    DELETE FROM account_aliases WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
  SQL
end
