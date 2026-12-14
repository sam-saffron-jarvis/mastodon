# frozen_string_literal: true

# Every statement against the `instances` materialized view. The Instance
# ActiveRecord model is retired; this module is the only application-level SQL
# surface for the view.
module InstanceQueries
  extend Qsql::Queries

  fragment :columns, 'domain, accounts_count'

  FindByDomain = one 'SELECT {columns} FROM instances WHERE domain = :domain LIMIT 1'

  ExistsByDomain = value 'SELECT 1 AS present FROM instances WHERE domain = :domain LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM instances'

  LocalStatusCount = value <<~SQL
    SELECT COALESCE(SUM(s.statuses_count), 0)::bigint
    FROM accounts a
    INNER JOIN account_stats s ON s.account_id = a.id
    WHERE a.domain IS NULL
  SQL

  LocalUserCount = value <<~SQL
    SELECT COUNT(*)
    FROM users u
    INNER JOIN accounts a ON a.id = u.account_id
    WHERE u.confirmed_at IS NOT NULL
      AND a.suspended_at IS NULL
      AND a.requested_deletion_at IS NULL
  SQL

  LocalAccountsWithoutDeletionRequest = many <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes
    FROM accounts a
    WHERE a.domain IS NULL
      AND a.requested_deletion_at IS NULL
    ORDER BY a.id ASC
    LIMIT :limit
  SQL

  LocalAccountsWithDeletionRequest = many <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes
    FROM accounts a
    WHERE a.domain IS NULL
      AND EXISTS (SELECT 1 FROM account_deletion_requests d WHERE d.account_id = a.id)
    ORDER BY a.id ASC
    LIMIT :limit
  SQL

  Domains = column 'SELECT domain FROM instances ORDER BY domain ASC'

  Populated = one <<~SQL
    SELECT relispopulated AS populated FROM pg_class WHERE relname = 'instances' LIMIT 1
  SQL

  Refresh = exec 'REFRESH MATERIALIZED VIEW instances'

  RefreshConcurrently = exec 'REFRESH MATERIALIZED VIEW CONCURRENTLY instances'

  # Instance named scopes. Each optional part is an explicit stock condition;
  # combinations are selected with Qsql variants.
  Rows = many <<~SQL
    SELECT {columns} FROM instances
    WHERE TRUE
      /*searchable*/
      /*matches_domain*/
      /*domain_starts_with*/
      /*subdomains*/
      /*domains_in*/
      /*with_domain_follows*/
    ORDER BY domain ASC
  SQL

  Rows.optional(:searchable, "AND NOT EXISTS (SELECT 1 FROM domain_blocks db WHERE db.domain = instances.domain)")
    .optional(:matches_domain, 'AND domain LIKE :matches_pattern')
    .optional(:domain_starts_with, 'AND domain ILIKE :starts_pattern')
    .optional(:subdomains, "AND reverse('.' || domain) LIKE reverse(:subdomain_pattern)")
    .optional(:domains_in, 'AND domain = ANY(:domains::varchar[])')
    .optional(:with_domain_follows, <<~SQL)
      AND domain = ANY(:domains::varchar[]) AND EXISTS (
        SELECT 1
        FROM follows
        JOIN accounts ON follows.account_id = accounts.id OR follows.target_account_id = accounts.id
        WHERE accounts.domain = instances.domain
      )
    SQL

  # Bounded keyset batches for Chewy importers walking the searchable view.
  Batch = many <<~SQL
    SELECT {columns} FROM instances
    WHERE TRUE
      /*searchable*/
      /*after_domain*/
    ORDER BY domain ASC
    LIMIT :limit
  SQL

  Batch.optional(:searchable, "AND NOT EXISTS (SELECT 1 FROM domain_blocks db WHERE db.domain = instances.domain)")
    .optional(:after_domain, 'AND domain > :after_domain')

  # Admin::InstancesController filters via InstanceFilter. The three row
  # statements keep the ordering column in the FROM clause explicitly: each
  # ordering is only valid with its matching join, so it is a separate query
  # instead of an optional part.
  FilterRowsDefault = many <<~SQL
    SELECT instances.domain, instances.accounts_count FROM instances
    /*limited_join*/
    /*allowed_join*/
    /*unavailable_join*/
    WHERE TRUE
      /*by_domain*/
      /*failing_domains*/
    ORDER BY instances.accounts_count DESC, instances.domain ASC
    LIMIT :limit OFFSET :offset
  SQL

  FilterRowsDefault.optional(:limited_join, 'INNER JOIN domain_blocks ON domain_blocks.domain = instances.domain')
    .optional(:allowed_join, 'INNER JOIN domain_allows ON domain_allows.domain = instances.domain')
    .optional(:unavailable_join, 'INNER JOIN unavailable_domains ON unavailable_domains.domain = instances.domain')
    .optional(:by_domain, 'AND instances.domain LIKE :matches_pattern')
    .optional(:failing_domains, 'AND instances.domain = ANY(:failing_domains::varchar[])')

  FilterRowsBlock = many <<~SQL
    SELECT instances.domain, instances.accounts_count FROM instances
    INNER JOIN domain_blocks ON domain_blocks.domain = instances.domain
    /*allowed_join*/
    /*unavailable_join*/
    WHERE TRUE
      /*by_domain*/
      /*failing_domains*/
    ORDER BY domain_blocks.id DESC, instances.accounts_count DESC, instances.domain ASC
    LIMIT :limit OFFSET :offset
  SQL

  FilterRowsBlock.optional(:allowed_join, 'INNER JOIN domain_allows ON domain_allows.domain = instances.domain')
    .optional(:unavailable_join, 'INNER JOIN unavailable_domains ON unavailable_domains.domain = instances.domain')
    .optional(:by_domain, 'AND instances.domain LIKE :matches_pattern')
    .optional(:failing_domains, 'AND instances.domain = ANY(:failing_domains::varchar[])')

  FilterRowsAllow = many <<~SQL
    SELECT instances.domain, instances.accounts_count FROM instances
    INNER JOIN domain_allows ON domain_allows.domain = instances.domain
    /*limited_join*/
    /*unavailable_join*/
    WHERE TRUE
      /*by_domain*/
      /*failing_domains*/
    ORDER BY domain_allows.id DESC, instances.accounts_count DESC, instances.domain ASC
    LIMIT :limit OFFSET :offset
  SQL

  FilterRowsAllow.optional(:limited_join, 'INNER JOIN domain_blocks ON domain_blocks.domain = instances.domain')
    .optional(:unavailable_join, 'INNER JOIN unavailable_domains ON unavailable_domains.domain = instances.domain')
    .optional(:by_domain, 'AND instances.domain LIKE :matches_pattern')
    .optional(:failing_domains, 'AND instances.domain = ANY(:failing_domains::varchar[])')

  FilterCount = value <<~SQL
    SELECT COUNT(*) FROM instances
    /*limited_join*/
    /*allowed_join*/
    /*unavailable_join*/
    WHERE TRUE
      /*by_domain*/
      /*failing_domains*/
  SQL

  FilterCount.optional(:limited_join, 'INNER JOIN domain_blocks ON domain_blocks.domain = instances.domain')
    .optional(:allowed_join, 'INNER JOIN domain_allows ON domain_allows.domain = instances.domain')
    .optional(:unavailable_join, 'INNER JOIN unavailable_domains ON unavailable_domains.domain = instances.domain')
    .optional(:by_domain, 'AND instances.domain LIKE :matches_pattern')
    .optional(:failing_domains, 'AND instances.domain = ANY(:failing_domains::varchar[])')
end
