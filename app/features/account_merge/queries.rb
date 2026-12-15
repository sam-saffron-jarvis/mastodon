# frozen_string_literal: true

module AccountMerge::Queries
  extend Qsql::Queries

  # These tables have no per-record merge hooks. Move only the owner, never
  # write back the rest of an object loaded before a concurrent edit.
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
  LockAccounts = column <<~SQL
    SELECT id FROM accounts WHERE id IN (:from_id, :into) ORDER BY id FOR UPDATE
  SQL
end
