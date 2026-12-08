# frozen_string_literal: true

module NativeTagFollowWriteQueries
  extend Qsql::Queries

  InsertFollow = value <<~SQL
    INSERT INTO tag_follows (account_id, tag_id, created_at, updated_at)
    VALUES (:account_id, :tag_id, :now, :now)
    ON CONFLICT (account_id, tag_id) DO NOTHING
    RETURNING id
  SQL

  DeleteFollow = exec <<~SQL
    DELETE FROM tag_follows WHERE account_id = :account_id AND tag_id = :tag_id
  SQL
end
