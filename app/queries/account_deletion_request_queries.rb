# frozen_string_literal: true

module AccountDeletionRequestQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_deletion_requests WHERE id = :id LIMIT 1"
  FindByAccountId = one "SELECT #{COLUMNS} FROM account_deletion_requests WHERE account_id = :account_id ORDER BY id ASC LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM account_deletion_requests'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM account_deletion_requests
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*account_ids*/
    /*order_id_asc*/ /*order_id_desc*/ /*limit*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:account_ids, 'AND account_id = ANY(:account_ids::bigint[])')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')

  Insert = one <<~SQL
    INSERT INTO account_deletion_requests (account_id, created_at, updated_at)
    VALUES (:account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_deletion_requests WHERE id = :id'
  DeleteByAccountId = exec 'DELETE FROM account_deletion_requests WHERE account_id = :account_id'
  DeleteAll = exec 'DELETE FROM account_deletion_requests'
end
