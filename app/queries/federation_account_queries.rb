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
end
