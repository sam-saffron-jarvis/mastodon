# frozen_string_literal: true

module FaspBackfillQueries
  extend Qsql::Queries

  fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

  ContentObjects = many <<~SQL
    SELECT s.* FROM statuses s
    JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL
      AND s.reblog_of_id IS NULL
      AND s.visibility IN (0, 1)
      AND a.indexable = TRUE
      /*before*/
    ORDER BY s.id DESC
    LIMIT :limit
  SQL
  ContentObjects.optional(:before, 'AND s.id < :before_id')

  ContentExistsBefore = value <<~SQL
    SELECT 1 AS one FROM statuses s
    JOIN accounts a ON a.id = s.account_id
    WHERE s.deleted_at IS NULL
      AND s.reblog_of_id IS NULL
      AND s.visibility IN (0, 1)
      AND a.indexable = TRUE
      AND s.id < :before_id
    LIMIT 1
  SQL

  AccountObjects = many <<~SQL
    SELECT {account_json} FROM accounts a
    WHERE a.discoverable = TRUE AND a.id <> -99 /*before*/
    ORDER BY a.id DESC
    LIMIT :limit
  SQL
  AccountObjects.optional(:before, 'AND a.id < :before_id')

  AccountExistsBefore = value <<~SQL
    SELECT 1 AS one FROM accounts a
    WHERE a.discoverable = TRUE AND a.id <> -99 AND a.id < :before_id
    LIMIT 1
  SQL
end
