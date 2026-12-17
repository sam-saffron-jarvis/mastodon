# frozen_string_literal: true

module EmailDomainBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, allow_with_approval, domain, parent_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM email_domain_blocks WHERE id = :id LIMIT 1"
  FindByDomain = one "SELECT #{COLUMNS} FROM email_domain_blocks WHERE domain = :domain ORDER BY id ASC LIMIT 1"
  ByDomainVariants = many <<~SQL
    SELECT #{COLUMNS} FROM email_domain_blocks
    WHERE domain = ANY(:domains::text[]) AND allow_with_approval = :allow_with_approval
    ORDER BY CHAR_LENGTH(domain) DESC, id ASC
  SQL
  ByParentId = many "SELECT #{COLUMNS} FROM email_domain_blocks WHERE parent_id = :parent_id ORDER BY id ASC"
  Count = value 'SELECT COUNT(*) FROM email_domain_blocks'

  ByIds = many "SELECT #{COLUMNS} FROM email_domain_blocks WHERE id = ANY(:ids::bigint[]) ORDER BY id"
  CountChildren = value 'SELECT COUNT(*) FROM email_domain_blocks WHERE parent_id = :parent_id'

  ApiPage = many <<~SQL
    SELECT #{COLUMNS} FROM email_domain_blocks
    WHERE (:before::bigint IS NULL OR id < :before) AND (:after::bigint IS NULL OR id > :after)
    ORDER BY id /*direction*/ LIMIT :limit
  SQL
  ApiPage.optional(:forward, direction: 'ASC')
    .optional(:backward, direction: 'DESC')

  ParentBatch = many <<~SQL
    SELECT #{COLUMNS} FROM email_domain_blocks
    WHERE parent_id IS NULL AND (:after_id::bigint IS NULL OR id > :after_id)
      AND (:allow_with_approval::boolean IS NULL OR allow_with_approval = :allow_with_approval)
    ORDER BY id LIMIT :limit
  SQL

  ExistsByDomain = value 'SELECT 1 AS one FROM email_domain_blocks WHERE domain = :domain LIMIT 1'
  ExistsByDomainExcept = value 'SELECT 1 AS one FROM email_domain_blocks WHERE domain = :domain AND id <> :except_id LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO email_domain_blocks (allow_with_approval, domain, parent_id, created_at, updated_at)
    VALUES (:allow_with_approval, :domain, :parent_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE email_domain_blocks SET allow_with_approval = :allow_with_approval, domain = :domain, parent_id = :parent_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM email_domain_blocks WHERE id = :id'
end
