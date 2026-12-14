# frozen_string_literal: true

module AccountDomainBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, domain, account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_domain_blocks WHERE id = :id LIMIT 1"

  Collection = many <<~SQL
    SELECT #{COLUMNS} FROM account_domain_blocks
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*domain*/ /*domains*/ /*id_lt*/ /*id_gt*/
    /*order_domain_length_desc*/ /*order_id_asc*/ /*order_id_desc*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:domain, 'AND domain = :domain')
    .optional(:domains, 'AND domain = ANY(:domains::text[])')
    .optional(:id_lt, 'AND id < :before_id')
    .optional(:id_gt, 'AND id > :after_id')
    .optional(:order_domain_length_desc, 'ORDER BY CHAR_LENGTH(domain) DESC, id ASC')
    .optional(:order_id_asc, 'ORDER BY id ASC')
    .optional(:order_id_desc, 'ORDER BY id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

  Count = value <<~SQL
    SELECT COUNT(*) FROM account_domain_blocks
    WHERE TRUE /*id*/ /*ids*/ /*account_id*/ /*domain*/ /*domains*/
  SQL
  Count.optional(:id, 'AND id = :id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:account_id, 'AND account_id = :account_id')
    .optional(:domain, 'AND domain = :domain')
    .optional(:domains, 'AND domain = ANY(:domains::text[])')

  Insert = one <<~SQL
    INSERT INTO account_domain_blocks (domain, account_id, created_at, updated_at)
    VALUES (:domain, :account_id, :created_at, :updated_at)
    RETURNING #{COLUMNS}
  SQL

  Update = one <<~SQL
    UPDATE account_domain_blocks SET domain = :domain, account_id = :account_id, updated_at = :updated_at
    WHERE id = :id RETURNING #{COLUMNS}
  SQL

  Delete = exec 'DELETE FROM account_domain_blocks WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM account_domain_blocks WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM account_domain_blocks WHERE account_id = :account_id'
  ExistsByAccountAndDomain = value 'SELECT 1 AS one FROM account_domain_blocks WHERE account_id = :account_id AND domain = :domain LIMIT 1'
  ExistsByAccountAndDomainExcept = value 'SELECT 1 AS one FROM account_domain_blocks WHERE account_id = :account_id AND domain = :domain AND id <> :except_id LIMIT 1'
end
