# frozen_string_literal: true

module AccountReachFilterQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(r) AS attributes FROM account_reach_filters r WHERE r.id = :id LIMIT 1'
  FindByAccountId = one 'SELECT to_jsonb(r) AS attributes FROM account_reach_filters r WHERE r.account_id = :account_id LIMIT 1'
  IdForAccount = value 'SELECT id FROM account_reach_filters WHERE account_id = :account_id'
  UnsaturatedIdForAccount = value 'SELECT id FROM account_reach_filters WHERE account_id = :account_id AND saturated = FALSE'
  IdExists = value 'SELECT id FROM account_reach_filters WHERE id = :id'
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
