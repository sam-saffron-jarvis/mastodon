# frozen_string_literal: true

module AccountFederation
  module Queries
    extend Qsql::Queries

    fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

    ByUri = one <<~SQL
      SELECT {account_json} FROM accounts a
      WHERE a.domain IS NOT NULL AND a.uri = :uri
      ORDER BY a.id ASC
      LIMIT 1
    SQL

    InvalidatedById = one <<~SQL
      SELECT {account_json} FROM accounts a
      WHERE a.domain IS NOT NULL AND a.id = :id AND left(a.username, 2) = '! '
    SQL

    # A known remote account with a null URI is distinct from a missing account.
    RefreshTarget = one 'SELECT uri FROM accounts WHERE domain IS NOT NULL AND id = :id'
  end
end
