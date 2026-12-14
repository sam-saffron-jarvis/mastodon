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

  Collection = many <<~SQL
    SELECT to_jsonb(n) AS attributes FROM account_moderation_notes n
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*target_account_id*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND n.id = :id')
    .optional(:ids, 'AND n.id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND n.account_id = :account_id')
    .optional(:target_account_id, 'AND n.target_account_id = :target_account_id')
    .optional(:chronological, order: 'ORDER BY n.id ASC')
    .optional(:recent, order: 'ORDER BY n.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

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
