# frozen_string_literal: true

module NativeTagFollowWriteQueries
  extend Qsql::Queries

  DeleteFollow = exec <<~SQL
    DELETE FROM tag_follows WHERE account_id = :account_id AND tag_id = :tag_id
  SQL
end
