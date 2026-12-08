# frozen_string_literal: true

module NativeBookmarkWriteQueries
  extend Qsql::Queries

  Exists = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM bookmarks WHERE account_id = :account_id AND status_id = :status_id)
  SQL

  Delete = exec <<~SQL
    DELETE FROM bookmarks WHERE id = :id
  SQL
end
