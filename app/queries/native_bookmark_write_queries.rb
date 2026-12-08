# frozen_string_literal: true

module NativeBookmarkWriteQueries
  extend Qsql::Queries

  Delete = exec <<~SQL
    DELETE FROM bookmarks WHERE id = :id
  SQL
end
