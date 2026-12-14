# frozen_string_literal: true

module AccountModerationNoteQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, target_account_id, content, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_moderation_notes WHERE id = :id LIMIT 1"

  ByAccountId = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE account_id = :account_id ORDER BY id ASC"
  ByTargetAccountId = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE target_account_id = :target_account_id ORDER BY id ASC"
  ByAccountIds = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE account_id = ANY(:account_ids::bigint[]) ORDER BY id ASC"
  ByTargetAccountIds = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE target_account_id = ANY(:target_account_ids::bigint[]) ORDER BY id ASC"

  Count = value 'SELECT COUNT(*) FROM account_moderation_notes'

  Insert = one <<~SQL
    INSERT INTO account_moderation_notes (account_id, target_account_id, content, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :content, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  ReassignAccountId = exec <<~SQL
    UPDATE account_moderation_notes SET account_id = :value, updated_at = :updated_at WHERE id = :id
  SQL

  ReassignTargetAccountId = exec <<~SQL
    UPDATE account_moderation_notes SET target_account_id = :value, updated_at = :updated_at WHERE id = :id
  SQL

  Delete = exec 'DELETE FROM account_moderation_notes WHERE id = :id'

  DeleteForTargetAccounts = exec <<~SQL
    DELETE FROM account_moderation_notes WHERE target_account_id = ANY(:target_account_ids::bigint[])
  SQL
end
