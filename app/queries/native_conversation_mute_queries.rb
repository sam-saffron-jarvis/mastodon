# frozen_string_literal: true

# Every conversation_mutes statement in the application. The ConversationMute
# ActiveRecord model is retired; this module is the only SQL surface for the
# table apart from the v1 timeline flag reader, which always selected it in SQL.
module NativeConversationMuteQueries
  extend Qsql::Queries

  # The retired model's `find_by(conversation:)` lookup shape on the owning
  # account: one row, no explicit order.
  Owned = one <<~SQL.squish
    SELECT id, account_id, conversation_id
    FROM conversation_mutes
    WHERE account_id = :account_id AND conversation_id = :conversation_id
    LIMIT 1
  SQL

  OwnedNullConversation = one <<~SQL.squish
    SELECT id, account_id, conversation_id
    FROM conversation_mutes
    WHERE account_id = :account_id AND conversation_id IS NULL
    LIMIT 1
  SQL

  # create_or_find_by! re-reads the unique-index winner with the adapter's
  # create_or_find_by_lock (FOR UPDATE) when a transaction is open.
  LockedOwned = one <<~SQL.squish
    SELECT id, account_id, conversation_id
    FROM conversation_mutes
    WHERE account_id = :account_id AND conversation_id = :conversation_id
    LIMIT 1
    FOR UPDATE
  SQL

  LockedOwnedNullConversation = one <<~SQL.squish
    SELECT id, account_id, conversation_id
    FROM conversation_mutes
    WHERE account_id = :account_id AND conversation_id IS NULL
    LIMIT 1
    FOR UPDATE
  SQL

  # create! inside create_or_find_by!'s savepoint. The table has no timestamps.
  Insert = one <<~SQL.squish
    INSERT INTO conversation_mutes (account_id, conversation_id)
    VALUES (:account_id, :conversation_id)
    RETURNING id, account_id, conversation_id
  SQL

  # The caller first looks up the owner pair, then deletes only that row.
  Delete = exec('DELETE FROM conversation_mutes WHERE id = :id').custom_plan

  # exists?(conversation:), owner-scoped.
  Exists = value <<~SQL.squish
    SELECT 1 AS present
    FROM conversation_mutes
    WHERE account_id = :account_id AND conversation_id = :conversation_id
    LIMIT 1
  SQL

  # select(:conversation_id).where(...).to_h { [conversation_id, true] }.
  MutesMap = column <<~SQL.squish
    SELECT conversation_id
    FROM conversation_mutes
    WHERE account_id = :account_id AND conversation_id = ANY(:conversation_ids::bigint[])
  SQL

  # DeleteAccountService's callback-free association purge. Stock's
  # `in_batches.delete_all` first reads the owner's primary keys in ascending
  # order, then deletes the yielded batch by primary key. Keep both statements
  # and the 1000-row boundary; the first batch has no cursor, later ones use
  # the last deleted primary key.
  PurgeFirstBatchIds = column <<~SQL.squish
    SELECT id
    FROM conversation_mutes
    WHERE account_id = :account_id
    ORDER BY id ASC
    LIMIT :limit
  SQL

  PurgeNextBatchIds = column <<~SQL.squish
    SELECT id
    FROM conversation_mutes
    WHERE account_id = :account_id AND id > :after_id
    ORDER BY id ASC
    LIMIT :limit
  SQL

  PurgeBatch = exec <<~SQL.squish
    DELETE FROM conversation_mutes
    WHERE account_id = :account_id AND id = ANY(:ids::bigint[])
  SQL
end
