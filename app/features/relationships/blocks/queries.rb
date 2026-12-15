# frozen_string_literal: true

module Relationships
  module Blocks
    module Queries
      extend Qsql::Queries

      fragment :fields, 'id, account_id, target_account_id, uri, created_at, updated_at'

      ExistsPair = value 'SELECT 1 AS one FROM blocks WHERE account_id = :account_id AND target_account_id = :target_account_id LIMIT 1'
      Insert = one <<~SQL.squish
        INSERT INTO blocks (uri, created_at, updated_at, account_id, target_account_id)
        VALUES (:uri, :created_at, :updated_at, :account_id, :target_account_id)
        RETURNING id, created_at, updated_at
      SQL
      InsertWithId = one <<~SQL.squish
        INSERT INTO blocks (id, uri, created_at, updated_at, account_id, target_account_id)
        VALUES (:id, :uri, :created_at, :updated_at, :account_id, :target_account_id)
        RETURNING id, created_at, updated_at
      SQL
      UpdateAll = one <<~SQL.squish
        UPDATE blocks SET uri = :uri, updated_at = :updated_at, account_id = :account_id, target_account_id = :target_account_id
        WHERE id = :id RETURNING id, updated_at
      SQL
      Delete = exec 'DELETE FROM blocks WHERE id = :id'

      Outgoing = many 'SELECT {fields} FROM blocks WHERE account_id = :account_id'
      Incoming = many 'SELECT {fields} FROM blocks WHERE target_account_id = :target_account_id'
      LocalBlockers = many <<~SQL
        SELECT {fields} FROM blocks b WHERE target_account_id = :target_account_id
          AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = b.account_id AND a.domain IS NULL)
      SQL
      AllTargets = column 'SELECT target_account_id FROM blocks WHERE account_id = :account_id'
      Targets = column 'SELECT target_account_id FROM blocks WHERE account_id = :account_id AND target_account_id = ANY(:ids::bigint[])'
      Sources = column 'SELECT account_id FROM blocks WHERE target_account_id = :target_account_id AND account_id = ANY(:ids::bigint[])'
      Excluded = column <<~SQL
        SELECT target_account_id FROM blocks WHERE account_id = :account_id
        UNION ALL
        SELECT account_id FROM blocks WHERE target_account_id = :account_id
      SQL

      ByPair = one 'SELECT {fields} FROM blocks WHERE account_id = :account_id AND target_account_id = :target_account_id'
      ByFederationUri = one 'SELECT {fields} FROM blocks WHERE account_id = :account_id AND uri = :uri LIMIT 1'

      VisiblePage = many <<~SQL
        WITH page AS (
          SELECT b.id, b.target_account_id, to_jsonb(a) - 'private_key' AS account_attributes
          FROM blocks b JOIN accounts a ON a.id = b.target_account_id
          WHERE b.account_id = :account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
            /*before*/ /*after*/
          ORDER BY b.id DESC LIMIT :limit
        )
        SELECT page.id, page.account_attributes, to_jsonb(s) AS stat_attributes,
               CASE WHEN u.id IS NOT NULL THEN jsonb_build_object(
                 'id', u.id, 'account_id', u.account_id, 'role_id', u.role_id, 'settings', u.settings
               ) END AS user_attributes
        FROM page
        LEFT JOIN account_stats s ON s.account_id = page.target_account_id
        LEFT JOIN LATERAL (SELECT id, account_id, role_id, settings FROM users WHERE account_id = page.target_account_id LIMIT 1) u ON TRUE
        ORDER BY page.id DESC
      SQL
      VisiblePage.optional(:before, 'AND b.id < :max_id').optional(:after, 'AND b.id > :since_id')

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
