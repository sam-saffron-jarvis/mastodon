# frozen_string_literal: true

# Follow-graph reads used for federation repair.
module FederationAccountQueries
  extend Qsql::Queries

  fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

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
