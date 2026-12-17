# frozen_string_literal: true

module AccountMerge
  module Queries
    extend Qsql::Queries

    DuplicatesByUri = many <<~SQL
      SELECT to_jsonb(a) - 'private_key' AS account_attributes
      FROM accounts a WHERE a.uri = :uri AND a.id <> :except_id ORDER BY a.id
    SQL

    TransferPolls = column <<~SQL
      UPDATE polls SET account_id = :into, updated_at = :now, lock_version = lock_version + 1
      WHERE account_id = :from_id RETURNING status_id
    SQL

    TransferPost = one <<~SQL
      UPDATE statuses SET account_id = :into, updated_at = :now
      WHERE id = :id AND account_id = :from_id AND deleted_at IS NULL RETURNING *
    SQL

    PostIds = column <<~SQL
      SELECT id FROM statuses WHERE account_id = :from_id AND deleted_at IS NULL /*before*/
      ORDER BY id DESC LIMIT 1000
    SQL
    PostIds.optional(:before, 'AND id < :before_id')

    # These tables have no per-record merge hooks. Move only the owner, never
    # write back the rest of an object loaded before a concurrent edit.
    MentionRecipients = exec <<~SQL
      UPDATE mentions m SET account_id = :into, updated_at = :now
      WHERE m.account_id = :from_id AND NOT EXISTS (
        SELECT 1 FROM mentions kept WHERE kept.status_id = m.status_id AND kept.account_id = :into
      )
    SQL
    Collections = exec <<~SQL
      UPDATE collections SET account_id = :into, updated_at = :now WHERE account_id = :from_id
    SQL
    CollectionMemberships = exec <<~SQL
      UPDATE collection_items i SET account_id = :into, updated_at = :now
      WHERE i.account_id = :from_id AND NOT EXISTS (
        SELECT 1 FROM collection_items kept WHERE kept.collection_id = i.collection_id AND kept.account_id = :into
      )
    SQL
    DeletionRequests = exec <<~SQL
      UPDATE account_deletion_requests SET account_id = :into, updated_at = :now WHERE account_id = :from_id
    SQL
    ListMemberships = exec <<~SQL
      UPDATE list_accounts l SET account_id = :into
      WHERE l.account_id = :from_id AND NOT EXISTS (
        SELECT 1 FROM list_accounts kept WHERE kept.list_id = l.list_id AND kept.account_id = :into
      )
    SQL
    ModerationNoteAuthors = exec <<~SQL
      UPDATE account_moderation_notes SET account_id = :into, updated_at = :now WHERE account_id = :from_id
    SQL
    ModerationNoteSubjects = exec <<~SQL
      UPDATE account_moderation_notes SET target_account_id = :into, updated_at = :now WHERE target_account_id = :from_id
    SQL
    AppealAuthors = exec <<~SQL
      UPDATE appeals SET account_id = :into, updated_at = :now WHERE account_id = :from_id
    SQL
    WarningSubjects = exec <<~SQL
      UPDATE account_warnings SET target_account_id = :into, updated_at = :now WHERE target_account_id = :from_id
    SQL
    BlockedEmailReferences = exec <<~SQL
      UPDATE canonical_email_blocks SET reference_account_id = :into, updated_at = :now WHERE reference_account_id = :from_id
    SQL
    LockAccounts = column <<~SQL
      SELECT id FROM accounts WHERE id IN (:from_id, :into) ORDER BY id FOR UPDATE
    SQL
  end
end
