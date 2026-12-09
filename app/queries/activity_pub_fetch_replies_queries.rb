# frozen_string_literal: true

module ActivityPubFetchRepliesQueries
  extend Qsql::Queries

  ParentAuthor = one <<~SQL.squish
    SELECT accounts.uri
    FROM statuses INNER JOIN accounts ON accounts.id = statuses.account_id
    WHERE statuses.id = :id AND statuses.deleted_at IS NULL
  SQL

  StoredParent = one <<~SQL.squish
    SELECT id FROM statuses
    WHERE deleted_at IS NULL AND uri = :uri::varchar
    ORDER BY id DESC LIMIT 1
  SQL

  StoredParentWithoutUri = one <<~SQL.squish
    SELECT id FROM statuses
    WHERE deleted_at IS NULL AND uri IS NULL
    ORDER BY id DESC LIMIT 1
  SQL
end
