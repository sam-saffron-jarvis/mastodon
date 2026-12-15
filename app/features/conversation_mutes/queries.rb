# frozen_string_literal: true

module ConversationMutes
  module Queries
    extend Qsql::Queries

    Owned = one <<~SQL
      SELECT id, account_id, conversation_id
      FROM conversation_mutes
      WHERE account_id = :account_id AND conversation_id = :conversation_id
      LIMIT 1
    SQL

    OwnedNullConversation = one <<~SQL
      SELECT id, account_id, conversation_id
      FROM conversation_mutes
      WHERE account_id = :account_id AND conversation_id IS NULL
      LIMIT 1
    SQL

    LockedOwned = one <<~SQL
      SELECT id, account_id, conversation_id
      FROM conversation_mutes
      WHERE account_id = :account_id AND conversation_id = :conversation_id
      LIMIT 1
      FOR UPDATE
    SQL

    LockedOwnedNullConversation = one <<~SQL
      SELECT id, account_id, conversation_id
      FROM conversation_mutes
      WHERE account_id = :account_id AND conversation_id IS NULL
      LIMIT 1
      FOR UPDATE
    SQL

    Insert = one <<~SQL
      INSERT INTO conversation_mutes (account_id, conversation_id)
      VALUES (:account_id, :conversation_id)
      RETURNING id, account_id, conversation_id
    SQL

    Delete = exec('DELETE FROM conversation_mutes WHERE id = :id').custom_plan

    Exists = value <<~SQL
      SELECT 1 AS present
      FROM conversation_mutes
      WHERE account_id = :account_id AND conversation_id = :conversation_id
      LIMIT 1
    SQL

    MutesMap = column <<~SQL
      SELECT conversation_id
      FROM conversation_mutes
      WHERE account_id = :account_id AND conversation_id = ANY(:conversation_ids::bigint[])
    SQL

    PurgeFirstBatchIds = column <<~SQL
      SELECT id
      FROM conversation_mutes
      WHERE account_id = :account_id
      ORDER BY id ASC
      LIMIT :limit
    SQL

    PurgeNextBatchIds = column <<~SQL
      SELECT id
      FROM conversation_mutes
      WHERE account_id = :account_id AND id > :after_id
      ORDER BY id ASC
      LIMIT :limit
    SQL

    PurgeBatch = exec <<~SQL
      DELETE FROM conversation_mutes
      WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
    SQL
  end
end
