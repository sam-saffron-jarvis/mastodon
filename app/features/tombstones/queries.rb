# frozen_string_literal: true

module Tombstones
  module Queries
    extend Qsql::Queries

    fragment :columns, 'id, account_id, by_moderator, uri, created_at, updated_at'

    Find = one 'SELECT {columns} FROM tombstones WHERE id = :id LIMIT 1'

    FindByUri = one 'SELECT {columns} FROM tombstones WHERE uri = :uri LIMIT 1'

    FindByUriAndAccount = one <<~SQL
      SELECT {columns} FROM tombstones
      WHERE uri = :uri AND account_id = :account_id /*by_moderator*/
      ORDER BY id LIMIT 1
    SQL
    FindByUriAndAccount.optional(:by_moderator, 'AND by_moderator IS NOT DISTINCT FROM :by_moderator')

    ExistsByUri = value 'SELECT 1 AS present FROM tombstones WHERE uri = :uri LIMIT 1'

    Insert = one <<~SQL
      INSERT INTO tombstones (account_id, by_moderator, uri, created_at, updated_at)
      VALUES (:account_id, :by_moderator, :uri, :created_at, :updated_at)
      RETURNING {columns}
    SQL

    Delete = exec 'DELETE FROM tombstones WHERE id = :id'

    DeleteByAccount = exec 'DELETE FROM tombstones WHERE account_id = :account_id'

    Update = one <<~SQL
      UPDATE tombstones
      SET account_id = :account_id, by_moderator = :by_moderator, uri = :uri, updated_at = :updated_at
      WHERE id = :id
      RETURNING {columns}
    SQL

    AccountPage = many <<~SQL
      SELECT {columns} FROM tombstones WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
    SQL
    AccountPage.optional(:after, 'AND id > :after_id')

    Count = value 'SELECT COUNT(*) FROM tombstones'

    Last = one 'SELECT {columns} FROM tombstones ORDER BY id DESC LIMIT 1'

    First = one 'SELECT {columns} FROM tombstones ORDER BY id ASC LIMIT 1'
  end
end
