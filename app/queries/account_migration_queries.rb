# frozen_string_literal: true

module AccountMigrationQueries
  extend Qsql::Queries

  COLUMNS = 'id, acct, followers_count, account_id, target_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_migrations WHERE id = :id LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM account_migrations'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM account_migrations
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*account_ids*/ /*created_at_gte*/
    /*order_id_asc*/ /*order_id_desc*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_ids, 'AND account_id = ANY(:account_ids::bigint[])')
    .optional(:created_at_gte, 'AND created_at >= :created_after')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

  Insert = one <<~SQL
    INSERT INTO account_migrations (acct, followers_count, account_id, target_account_id, created_at, updated_at)
    VALUES (:acct, :followers_count, :account_id, :target_account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE account_migrations SET acct = :acct, followers_count = :followers_count, account_id = :account_id,
      target_account_id = :target_account_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_migrations WHERE id = :id'
  DeleteByAccountId = exec 'DELETE FROM account_migrations WHERE account_id = :account_id'
end
