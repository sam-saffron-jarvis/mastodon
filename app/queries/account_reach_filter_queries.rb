# frozen_string_literal: true

module AccountReachFilterQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(r) AS attributes FROM account_reach_filters r WHERE r.id = :id LIMIT 1'
  FindByAccountId = one 'SELECT to_jsonb(r) AS attributes FROM account_reach_filters r WHERE r.account_id = :account_id LIMIT 1'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(r) AS attributes FROM account_reach_filters r
    WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*account_id*/ /*account_ids*/ /*saturated*/
      /*not_saturated*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND r.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND r.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:account_id, 'AND r.account_id = :account_id')
    .optional(:account_ids, 'AND r.account_id = ANY(:account_ids::bigint[])')
    .optional(:saturated, 'AND r.saturated = TRUE')
    .optional(:not_saturated, 'AND r.saturated = FALSE')
    .optional(:by_id_asc, order: 'ORDER BY r.id ASC')
    .optional(:by_id_desc, order: 'ORDER BY r.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Count = value 'SELECT count(*) FROM account_reach_filters r'
  Insert = one <<~SQL.squish
    INSERT INTO account_reach_filters (account_id, bloom_filter, salt, saturated, created_at, updated_at)
    VALUES (:account_id, decode(:bloom_filter_hex, 'hex'), :salt, :saturated, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL.squish
    INSERT INTO account_reach_filters (id, account_id, bloom_filter, salt, saturated, created_at, updated_at)
    VALUES (:id, :account_id, decode(:bloom_filter_hex, 'hex'), :salt, :saturated, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL.squish
    UPDATE account_reach_filters SET account_id = :account_id, bloom_filter = decode(:bloom_filter_hex, 'hex'),
      salt = :salt, saturated = :saturated, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_reach_filters WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM account_reach_filters WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM account_reach_filters WHERE account_id = :account_id'
end
