# frozen_string_literal: true

module BlockQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(b) AS attributes FROM blocks b WHERE b.id = :id LIMIT 1'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(b) AS attributes FROM blocks b
    WHERE TRUE /*id*/ /*id_null*/ /*ids*/ /*account_id*/ /*account_ids*/ /*target_account_id*/ /*target_account_ids*/ /*except_account_ids*/ /*except_target_account_ids*/ /*uri*/ /*id_lt*/ /*id_gt*/ /*target_without_suspended*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND b.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:ids, 'AND b.id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND b.account_id = :account_id')
    .optional(:account_ids, 'AND b.account_id = ANY(:account_ids::bigint[])')
    .optional(:target_account_id, 'AND b.target_account_id = :target_account_id')
    .optional(:target_account_ids, 'AND b.target_account_id = ANY(:target_account_ids::bigint[])')
    .optional(:except_account_ids, 'AND b.account_id <> ALL(:except_account_ids::bigint[])')
    .optional(:except_target_account_ids, 'AND b.target_account_id <> ALL(:except_target_account_ids::bigint[])')
    .optional(:uri, 'AND b.uri = :uri')
    .optional(:id_lt, 'AND b.id < :max_id')
    .optional(:id_gt, 'AND b.id > :since_id')
    .optional(:target_without_suspended, <<~SQL.squish)
      AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = b.target_account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL)
    SQL
    .optional(:latest, order: 'ORDER BY b.id DESC')
    .optional(:ascending, order: 'ORDER BY b.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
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
  DeleteWhere = exec 'DELETE FROM blocks WHERE TRUE /*account_id*/ /*target_account_id*/'
  DeleteWhere.optional(:account_id, 'AND account_id = :account_id')
    .optional(:target_account_id, 'AND target_account_id = :target_account_id')
end
