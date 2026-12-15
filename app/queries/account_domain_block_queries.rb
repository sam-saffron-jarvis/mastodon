# frozen_string_literal: true

module AccountDomainBlockQueries
  extend Qsql::Queries

  COLUMNS = 'id, domain, account_id, created_at, updated_at'

  Find = one "SELECT #{COLUMNS} FROM account_domain_blocks WHERE id = :id LIMIT 1"

  FindExact = one "SELECT #{COLUMNS} FROM account_domain_blocks WHERE account_id = :account_id AND domain = :domain LIMIT 1"
  DomainsForAccount = column 'SELECT domain FROM account_domain_blocks WHERE account_id = :account_id'
  BlockedDomains = column <<~SQL
    SELECT domain FROM account_domain_blocks
    WHERE account_id = :account_id AND domain = ANY(:domains::text[])
  SQL

  PreviewCounts = one <<~SQL
    SELECT (
      SELECT count(*) FROM follows f
      JOIN accounts peer ON peer.id = f.target_account_id
      WHERE f.account_id = :account_id
        AND peer.domain IS NOT DISTINCT FROM :domain AND peer.requested_deletion_at IS NULL
    ) AS following_count, (
      SELECT count(*) FROM follows f
      JOIN accounts peer ON peer.id = f.account_id
      WHERE f.target_account_id = :account_id
        AND peer.domain IS NOT DISTINCT FROM :domain AND peer.requested_deletion_at IS NULL
    ) AS followers_count
  SQL

  DomainBlockPage = many <<~SQL
    SELECT id, domain FROM account_domain_blocks
    WHERE account_id = :account_id /*before*/ /*after*/
    ORDER BY id DESC LIMIT :limit
  SQL
  DomainBlockPage.optional(:before, 'AND id < :max_id')
    .optional(:after, 'AND id > :since_id')

  AccountBlocksBatch = many(<<~SQL).optional(:after, 'AND id > :after_id')
    SELECT #{COLUMNS} FROM account_domain_blocks
    WHERE account_id = :account_id /*after*/
    ORDER BY id ASC LIMIT :limit
  SQL

  ForAccount = many("SELECT #{COLUMNS} FROM account_domain_blocks WHERE account_id = :account_id /*domain*/")
    .optional(:domain, 'AND domain = :domain')
  CountForAccount = value 'SELECT COUNT(*) FROM account_domain_blocks WHERE account_id = :account_id'
  CountExact = value 'SELECT COUNT(*) FROM account_domain_blocks WHERE account_id = :account_id AND domain = :domain'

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
