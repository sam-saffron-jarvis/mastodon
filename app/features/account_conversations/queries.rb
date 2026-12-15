# frozen_string_literal: true

module AccountConversations
  module Queries
    extend Qsql::Queries

    CountAccountConversations = value 'SELECT COUNT(*) FROM account_conversations'

    FindAccountConversation = one 'SELECT * FROM account_conversations WHERE id = :id'
    InsertAccountConversation = one <<~SQL
      INSERT INTO account_conversations (account_id, conversation_id, last_status_id, lock_version,
                                         participant_account_ids, status_ids, unread)
      VALUES (:account_id, :conversation_id, :last_status_id, :lock_version,
              :participant_account_ids::bigint[], :status_ids::bigint[], :unread)
      RETURNING *
    SQL
    UpdateAccountConversation = one <<~SQL
      UPDATE account_conversations SET last_status_id = :last_status_id, lock_version = lock_version + 1,
        participant_account_ids = :participant_account_ids::bigint[], status_ids = :status_ids::bigint[],
        unread = :unread
      WHERE id = :id AND account_id = :account_id AND lock_version = :lock_version
      RETURNING *
    SQL
    DeleteAccountConversation = exec 'DELETE FROM account_conversations WHERE id = :id AND account_id = :account_id AND lock_version = :lock_version'
    AccountConversationsByMaxId = many <<~SQL
      SELECT * FROM account_conversations
      WHERE account_id = :account_id
        AND (:max_id::bigint IS NULL OR last_status_id < :max_id)
        AND (:since_id::bigint IS NULL OR last_status_id > :since_id)
      ORDER BY last_status_id DESC LIMIT :limit
    SQL
    AccountConversationsByMinId = many <<~SQL
      SELECT * FROM account_conversations
      WHERE account_id = :account_id
        AND (:min_id::bigint IS NULL OR last_status_id > :min_id)
        AND (:max_id::bigint IS NULL OR last_status_id < :max_id)
      ORDER BY last_status_id ASC LIMIT :limit
    SQL
    AccountConversationsForAccount = many <<~SQL
      SELECT * FROM account_conversations WHERE account_id = :account_id ORDER BY last_status_id DESC
    SQL
    FindAccountConversationForAccount = one <<~SQL
      SELECT * FROM account_conversations WHERE id = :id AND account_id = :account_id
    SQL
    ParticipantBatch = many(<<~SQL)
      SELECT * FROM account_conversations
      WHERE account_id = :account_id AND :participant_id = ANY(participant_account_ids) AND id > :after_id
      ORDER BY id LIMIT 1000
    SQL
    AccountConversationMatching = one <<~SQL
      SELECT * FROM account_conversations
      WHERE account_id = :account_id AND conversation_id = :conversation_id
        AND participant_account_ids = :participant_account_ids::bigint[] LIMIT 1
    SQL

    AccountConversationsContainingStatus = many <<~SQL
      SELECT * FROM account_conversations
      WHERE conversation_id = :conversation_id AND :status_id = ANY(status_ids)
      ORDER BY id FOR UPDATE
    SQL
  end
end
