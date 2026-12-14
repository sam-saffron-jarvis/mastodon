# frozen_string_literal: true

module AccountNoteQueries
  extend Qsql::Queries

  COLUMNS = 'id, comment, account_id, target_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_notes WHERE id = :id LIMIT 1"
  Count = value 'SELECT COUNT(*) FROM account_notes'

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM account_notes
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
    INSERT INTO account_notes (comment, account_id, target_account_id, created_at, updated_at)
    VALUES (:comment, :account_id, :target_account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE account_notes SET comment = :comment, account_id = :account_id, target_account_id = :target_account_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_notes WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM account_notes WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM account_notes WHERE account_id = :account_id'
  ExistsPair = value 'SELECT 1 AS one FROM account_notes WHERE account_id = :account_id AND target_account_id = :target_account_id LIMIT 1'
  ExistsPairExcept = value 'SELECT 1 AS one FROM account_notes WHERE account_id = :account_id AND target_account_id = :target_account_id AND id <> :except_id LIMIT 1'
end
