# frozen_string_literal: true

module AccountNoteQueries
  extend Qsql::Queries

  COLUMNS = 'id, comment, account_id, target_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_notes WHERE id = :id LIMIT 1"
  FindPair = one "SELECT #{COLUMNS} FROM account_notes WHERE account_id = :account_id AND target_account_id = :target_account_id"
  CommentsForTargets = many(<<~SQL).skip_if_empty(:target_account_ids)
    SELECT target_account_id, comment FROM account_notes
    WHERE account_id = :account_id AND target_account_id = ANY(:target_account_ids::bigint[])
  SQL

  TargetedNotesPage = many(<<~SQL).optional(:after, 'AND n.id > :after_id')
    SELECT n.*, u.locale AS author_locale
    FROM account_notes n
    LEFT JOIN users u ON u.account_id = n.account_id
    WHERE n.target_account_id = :target_account_id /*after*/
    ORDER BY n.id ASC LIMIT :limit
  SQL

  TouchingAccountIds = column 'SELECT id FROM account_notes WHERE account_id = :account_id OR target_account_id = :account_id'
  OutgoingIds = column 'SELECT id FROM account_notes WHERE account_id = :account_id ORDER BY id'
  IncomingIds = column 'SELECT id FROM account_notes WHERE target_account_id = :account_id ORDER BY id'

  ReassignOwner = one <<~SQL
    UPDATE account_notes SET account_id = :new_account_id, updated_at = :now
    WHERE id = :id AND account_id = :old_account_id
    RETURNING account_id, target_account_id
  SQL
  ReassignTarget = one <<~SQL
    UPDATE account_notes SET target_account_id = :new_account_id, updated_at = :now
    WHERE id = :id AND target_account_id = :old_account_id
    RETURNING account_id, target_account_id
  SQL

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
