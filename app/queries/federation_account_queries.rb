# frozen_string_literal: true

# Narrow remote-account lookups for ActivityPub services and workers. Remote
# accounts are identified by the stock `Account.remote` scope (domain IS NOT
# NULL); callers must not fall back to local accounts by URI.
module FederationAccountQueries
  extend Qsql::Queries

  fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

  FindRemoteByUri = one <<~SQL.squish
    SELECT {account_json} FROM accounts a
    WHERE a.domain IS NOT NULL AND a.uri = :uri
    ORDER BY a.id ASC
    LIMIT 1
  SQL

  FindRemoteById = one <<~SQL.squish
    SELECT {account_json} FROM accounts a
    WHERE a.domain IS NOT NULL AND a.id = :id
    LIMIT 1
  SQL

  UnexpectedLocalFollowerAccounts = many <<~SQL.squish
    SELECT {account_json}
    FROM follows f JOIN accounts a ON a.id = f.account_id
    WHERE f.target_account_id = :account_id
      AND a.domain IS NULL
      AND a.requested_deletion_at IS NULL
      AND f.account_id <> ALL(:expected_ids::bigint[])
    ORDER BY f.id DESC
  SQL

  LocalFollowerRelationsForAccount = many <<~SQL.squish
    SELECT to_jsonb(f) AS follow_attributes, {account_json}
    FROM follows f JOIN accounts a ON a.id = f.account_id
    WHERE f.target_account_id = :target_account_id
      AND a.domain IS NULL
    ORDER BY f.id ASC
  SQL
end
