# frozen_string_literal: true

module ActivityPubFetchRepliesQueries
  extend Qsql::Queries

  ParentAuthor = one <<~SQL.squish
    SELECT accounts.uri
    FROM statuses INNER JOIN accounts ON accounts.id = statuses.account_id
    WHERE statuses.id = :id AND statuses.deleted_at IS NULL
  SQL
end
