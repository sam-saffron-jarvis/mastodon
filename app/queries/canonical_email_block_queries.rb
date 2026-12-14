# frozen_string_literal: true

module CanonicalEmailBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, canonical_email_hash, reference_account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE id = :id LIMIT 1"
  FindByHash = one "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash ORDER BY id ASC LIMIT 1"
  All = many "SELECT #{COLUMNS} FROM canonical_email_blocks ORDER BY id ASC"
  ByHash = many "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash ORDER BY id ASC"
  ByReferenceAccountId = many "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE reference_account_id = :reference_account_id ORDER BY id ASC"
  ByReferenceAccountIds = many "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE reference_account_id = ANY(:reference_account_ids::bigint[]) ORDER BY id ASC"
  ByIds = many "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE id = ANY(:ids::bigint[]) ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM canonical_email_blocks'

  ExistsByHash = value 'SELECT 1 AS one FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash LIMIT 1'
  ExistsByHashExcept = value 'SELECT 1 AS one FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash AND id <> :id LIMIT 1'
  ExistsByReferenceAccountId = value 'SELECT 1 AS one FROM canonical_email_blocks WHERE reference_account_id = :reference_account_id LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO canonical_email_blocks (canonical_email_hash, reference_account_id, created_at, updated_at)
    VALUES (:canonical_email_hash, :reference_account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  ReassignReferenceAccountId = exec <<~SQL
    UPDATE canonical_email_blocks SET reference_account_id = :value, updated_at = :updated_at WHERE id = :id
  SQL

  Delete = exec 'DELETE FROM canonical_email_blocks WHERE id = :id'
  DeleteByReferenceAccountId = exec 'DELETE FROM canonical_email_blocks WHERE reference_account_id = :reference_account_id'
  DeleteByHash = exec 'DELETE FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash'
end
