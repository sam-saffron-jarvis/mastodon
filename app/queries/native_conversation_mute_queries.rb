# frozen_string_literal: true

module NativeConversationMuteQueries
  extend Qsql::Queries

  Mute = value <<~SQL
    WITH existing AS (
      SELECT id FROM conversation_mutes WHERE account_id = :account_id AND conversation_id = :conversation_id
    ), inserted AS (
      INSERT INTO conversation_mutes (account_id, conversation_id)
      SELECT :account_id, :conversation_id WHERE NOT EXISTS (SELECT 1 FROM existing)
      ON CONFLICT (account_id, conversation_id) DO NOTHING
      RETURNING id
    )
    SELECT id FROM existing
    UNION ALL
    SELECT id FROM inserted
  SQL

  Unmute = exec <<~SQL
    DELETE FROM conversation_mutes WHERE id = (
      SELECT id FROM conversation_mutes WHERE account_id = :account_id AND conversation_id = :conversation_id
    )
  SQL
end
