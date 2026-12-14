# frozen_string_literal: true

module AccountPinQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, target_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_pins WHERE id = :id LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM account_pins'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM account_pins
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*account_ids*/ /*target_account_id*/ /*target_account_ids*/
    /*order_id_asc*/ /*order_id_desc*/ /*limit*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_ids, 'AND account_id = ANY(:account_ids::bigint[])')
    .optional(:target_account_id, 'AND target_account_id = :target_account_id')
    .optional(:target_account_ids, 'AND target_account_id = ANY(:target_account_ids::bigint[])')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')

  Insert = one <<~SQL
    INSERT INTO account_pins (account_id, target_account_id, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_pins WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM account_pins WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM account_pins WHERE account_id = :account_id'
end
