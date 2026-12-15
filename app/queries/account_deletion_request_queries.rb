# frozen_string_literal: true

module AccountDeletionRequestQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_deletion_requests WHERE id = :id LIMIT 1"
  FindByAccountId = one "SELECT #{COLUMNS} FROM account_deletion_requests WHERE account_id = :account_id ORDER BY id ASC LIMIT 1"
  OldestById = many "SELECT #{COLUMNS} FROM account_deletion_requests ORDER BY id LIMIT :limit"

  Insert = one <<~SQL
    INSERT INTO account_deletion_requests (account_id, created_at, updated_at)
    VALUES (:account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_deletion_requests WHERE id = :id'
  DeleteByAccountId = exec 'DELETE FROM account_deletion_requests WHERE account_id = :account_id'
end
