# frozen_string_literal: true

module AccountModerationNoteQueries
  extend Qsql::Queries

  COLUMNS = 'id, account_id, target_account_id, content, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_moderation_notes WHERE id = :id LIMIT 1"

  ByAccountId = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE account_id = :account_id ORDER BY id ASC"
  ByTargetAccountId = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE target_account_id = :target_account_id ORDER BY id ASC"
  ByAccountIds = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE account_id = ANY(:account_ids::bigint[]) ORDER BY id ASC"
  ByTargetAccountIds = many "SELECT #{COLUMNS} FROM account_moderation_notes WHERE target_account_id = ANY(:target_account_ids::bigint[]) ORDER BY id ASC"

  ForReview = many <<~SQL
    SELECT to_jsonb(n) AS note, to_jsonb(a) - 'private_key' AS author
    FROM account_moderation_notes n JOIN accounts a ON a.id = n.account_id
    WHERE n.target_account_id = :target_account_id ORDER BY n.id ASC
  SQL

  CountsForTargets = many(<<~SQL).index_by(:target_account_id).skip_if_empty(:target_account_ids)
    SELECT target_account_id, COUNT(*) AS note_count FROM account_moderation_notes
    WHERE target_account_id = ANY(:target_account_ids::bigint[]) GROUP BY target_account_id
  SQL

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

  InsertWithId = one <<~SQL
    INSERT INTO account_moderation_notes (id, content, created_at, updated_at, account_id, target_account_id)
    VALUES (:id, :content, :created_at, :updated_at, :account_id, :target_account_id)
    RETURNING id, created_at, updated_at
  SQL

  UpdateAll = one <<~SQL
    UPDATE account_moderation_notes SET content = :content, updated_at = :updated_at,
      account_id = :account_id, target_account_id = :target_account_id
    WHERE id = :id RETURNING id, updated_at
  SQL

  DeleteWhere = exec 'DELETE FROM account_moderation_notes WHERE TRUE /*account_id*/ /*target_account_id*/'
  DeleteWhere.optional(:account_id, 'AND account_id = :account_id')
    .optional(:target_account_id, 'AND target_account_id = ANY(:target_account_ids::bigint[])')

end
