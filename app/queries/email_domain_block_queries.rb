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

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM email_domain_blocks
    WHERE TRUE /*parents*/ /*id*/ /*ids*/ /*domain*/ /*domains*/ /*parent_id*/ /*allow_with_approval*/
      /*match*/ /*order_id_desc*/ /*order_id_asc*/ /*order_length_desc*/
  SQL
  Collection.optional(:parents, 'AND parent_id IS NULL')
    .optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:domain, 'AND domain = :domain')
    .optional(:domains, 'AND domain = ANY(:domains::text[])')
    .optional(:parent_id, 'AND parent_id = :parent_id')
    .optional(:allow_with_approval, 'AND allow_with_approval = :allow_with_approval')
    .optional(:match, "AND domain ILIKE '%' || :match || '%'")
    .optional(:order_id_desc, order: 'ORDER BY id DESC')
    .optional(:order_id_asc, order: 'ORDER BY id ASC')
    .optional(:order_length_desc, order: 'ORDER BY CHAR_LENGTH(domain) DESC, id ASC')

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
