# frozen_string_literal: true

module ActivityPubContextQueries
  extend Qsql::Queries

  Local = one <<~SQL
    SELECT * FROM conversations
    WHERE parent_account_id = :account_id AND parent_status_id = :status_id AND uri IS NULL
    LIMIT 1
  SQL

  Page = many <<~SQL
    SELECT * FROM statuses
    WHERE conversation_id = :conversation_id AND deleted_at IS NULL
      AND visibility IN (0, 1) AND id > :min_id
    ORDER BY id ASC LIMIT :limit
  SQL
end
