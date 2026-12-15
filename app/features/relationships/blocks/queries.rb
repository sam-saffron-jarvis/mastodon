# frozen_string_literal: true

module Relationships
  module Blocks
    module Queries
      extend Qsql::Queries

      fragment :fields, 'id, account_id, target_account_id, uri, created_at, updated_at'

      ByPair = one 'SELECT {fields} FROM blocks WHERE account_id = :account_id AND target_account_id = :target_account_id'
      ByFederationUri = one 'SELECT {fields} FROM blocks WHERE account_id = :account_id AND uri = :uri LIMIT 1'

      InsertPair = one <<~SQL
        INSERT INTO blocks (account_id, target_account_id, uri, created_at, updated_at)
        VALUES (:account_id, :target_account_id, :uri, :now, :now)
        ON CONFLICT (account_id, target_account_id) DO NOTHING
        RETURNING {fields}
      SQL

      UpdateFederationUri = one <<~SQL
        UPDATE blocks SET uri = :uri, updated_at = :now
        WHERE id = :id AND account_id = :account_id AND target_account_id = :target_account_id
        RETURNING {fields}
      SQL

      DeletePair = one <<~SQL
        DELETE FROM blocks
        WHERE account_id = :account_id AND target_account_id = :target_account_id
          AND (:expected_id::bigint IS NULL OR id = :expected_id)
          AND (NOT :match_uri::boolean OR uri IS NOT DISTINCT FROM :expected_uri)
        RETURNING {fields}
      SQL
    end
  end
end
