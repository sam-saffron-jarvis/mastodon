# frozen_string_literal: true

module CanonicalEmailBlocks
  module Queries
    extend Qsql::Queries

    COLUMNS = 'id, canonical_email_hash, reference_account_id, created_at, updated_at'

    Find = one "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE id = :id LIMIT 1"
    ByHash = many "SELECT #{COLUMNS} FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash ORDER BY id ASC"
    Page = many <<~SQL
      SELECT #{COLUMNS} FROM canonical_email_blocks
      WHERE TRUE /*before*/ /*after*/ /*ordering*/ LIMIT :limit
    SQL
    Page.optional(:before, 'AND id < :before_id')
      .optional(:after, 'AND id > :after_id')
      .optional(:newer, ordering: 'ORDER BY id ASC')
      .optional(:older, ordering: 'ORDER BY id DESC')
    CountForAccount = value 'SELECT COUNT(*) FROM canonical_email_blocks WHERE reference_account_id = :reference_account_id'
    Count = value 'SELECT COUNT(*) FROM canonical_email_blocks'

    ExistsByHash = value 'SELECT 1 AS one FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash LIMIT 1'
    ExistsByHashExcept = value 'SELECT 1 AS one FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash AND id <> :id LIMIT 1'

    Insert = one <<~SQL
      INSERT INTO canonical_email_blocks (canonical_email_hash, reference_account_id, created_at, updated_at)
      VALUES (:canonical_email_hash, :reference_account_id, :created_at, :updated_at)
      RETURNING #{COLUMNS}
    SQL

    Delete = exec 'DELETE FROM canonical_email_blocks WHERE id = :id'
    DeleteByReferenceAccountId = exec 'DELETE FROM canonical_email_blocks WHERE reference_account_id = :reference_account_id'
    DeleteByHash = exec 'DELETE FROM canonical_email_blocks WHERE canonical_email_hash = :canonical_email_hash'
  end
end
