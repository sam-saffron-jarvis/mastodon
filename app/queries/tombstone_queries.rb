# frozen_string_literal: true

# Every remaining statement against tombstones. The Tombstone ActiveRecord
# model is retired; this module is the only application-level SQL surface for
# the table.
module TombstoneQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, by_moderator, uri, created_at, updated_at'

  Find = one 'SELECT {columns} FROM tombstones WHERE id = :id LIMIT 1'

  FindByUri = one 'SELECT {columns} FROM tombstones WHERE uri = :uri LIMIT 1'

  # `find_or_create_by(uri:, account:)`: the lookup keys are the assigned
  # attributes, including the timestamps and by_moderator when given.
  FindByUriAndAccount = one 'SELECT {columns} FROM tombstones WHERE uri = :uri AND account_id = :account_id LIMIT 1'

  ExistsByUri = value 'SELECT 1 AS present FROM tombstones WHERE uri = :uri LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO tombstones (account_id, by_moderator, uri, created_at, updated_at)
    VALUES (:account_id, :by_moderator, :uri, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM tombstones WHERE id = :id'

  DeleteByAccount = exec 'DELETE FROM tombstones WHERE account_id = :account_id'

  Update = exec <<~SQL
    UPDATE tombstones
    SET account_id = :account_id, by_moderator = :by_moderator, uri = :uri, updated_at = :updated_at
    WHERE id = :id
  SQL

  IdsForAccount = column 'SELECT id FROM tombstones WHERE account_id = :account_id ORDER BY id ASC'

  Count = value 'SELECT COUNT(*) FROM tombstones'

  Last = one 'SELECT {columns} FROM tombstones ORDER BY id DESC LIMIT 1'

  First = one 'SELECT {columns} FROM tombstones ORDER BY id ASC LIMIT 1'
end
