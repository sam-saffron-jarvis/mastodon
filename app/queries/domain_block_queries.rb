# frozen_string_literal: true

# Every remaining statement against domain_blocks. The DomainBlock ActiveRecord
# model is retired; this module is the only application-level SQL surface for
# the table.
module DomainBlockQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL
    id, domain, obfuscate, private_comment, public_comment, reject_media,
    reject_reports, severity, created_at, updated_at, moderation_subscription_id
  SQL

  # Page over just the affected domains. Recheck domain membership and the
  # timestamp on each write: moderation by an individual admin must survive.
  MediaBatch = many <<~SQL
    SELECT m.* FROM media_attachments m JOIN accounts a ON a.id = m.account_id
    WHERE a.domain = ANY(:domains::varchar[]) AND m.id > :after_id
    ORDER BY m.id LIMIT 1000
  SQL

  DomainAccounts = column <<~SQL
    SELECT id FROM accounts WHERE domain = ANY(:domains::varchar[])
      AND id > :after_id /*suspended_by_block*/
    ORDER BY id LIMIT 1000
  SQL
  DomainAccounts.optional(:suspended_by_block, 'AND suspended_at = :created_at')

  fragment :targets, 'id = ANY(:ids::bigint[]) AND domain = ANY(:domains::varchar[])'

  SilenceAccounts = exec <<~SQL
    UPDATE accounts SET silenced_at = :created_at
    WHERE {targets} AND silenced_at IS NULL
  SQL
  SuspendAccounts = exec <<~SQL
    UPDATE accounts SET suspended_at = :created_at, suspension_origin = 0
    WHERE {targets} AND suspended_at IS NULL
  SQL
  UnsilenceAccounts = exec <<~SQL
    UPDATE accounts SET silenced_at = NULL
    WHERE {targets} AND silenced_at = :created_at
  SQL
  UnsuspendAccounts = exec <<~SQL
    UPDATE accounts SET suspended_at = NULL, suspension_origin = NULL
    WHERE {targets} AND suspended_at = :created_at
  SQL

  Find = one 'SELECT {columns} FROM domain_blocks WHERE id = :id LIMIT 1'

  FindByDomain = one 'SELECT {columns} FROM domain_blocks WHERE domain = :domain LIMIT 1'

  # DomainBlock.rule_for: most specific matching domain variant first.
  RuleFor = one <<~SQL
    SELECT {columns} FROM domain_blocks
    WHERE domain = ANY(:domains::varchar[])
    ORDER BY CHAR_LENGTH(domain) DESC
    LIMIT 1
  SQL

  Exists = value <<~SQL
    SELECT 1 AS present FROM domain_blocks
    WHERE domain = :domain /*severity*/
    LIMIT 1
  SQL

  Exists.optional(:severity, 'AND severity = :severity')

  Rows = many <<~SQL
    SELECT {columns} FROM domain_blocks
    WHERE TRUE
      /*domains*/
      /*not_domains*/
      /*severities*/
      /*reject_media*/
      /*moderation_subscription*/
      /*ids*/
      /*limitations*/
    ORDER BY /*order*/ id ASC
  SQL

  Rows.optional(:domains, 'AND domain = ANY(:domains::varchar[])')
    .optional(:domain_patterns, domains: 'AND domain LIKE ANY(:domain_patterns::varchar[])')
    .optional(:domains_or_patterns, domains: 'AND (domain = ANY(:domains::varchar[]) OR domain LIKE ANY(:domain_patterns::varchar[]))')
    .optional(:not_domains, 'AND domain <> ALL(:not_domains::varchar[])')
    .optional(:severities, 'AND severity = ANY(:severities::int[])')
    .optional(:reject_media, 'AND reject_media = true')
    .optional(:moderation_subscription, 'AND moderation_subscription_id = :moderation_subscription_id')
    .optional(:ids, 'AND id = ANY(:ids::bigint[])')
    .optional(:limitations, 'AND (severity IN (0, 1) OR reject_media = true)')
    .optional(:order_asc, order: 'id ASC,')
    .optional(:order_desc, order: 'id DESC,')
    .optional(:order_by_severity, order: 'CASE severity WHEN 2 THEN 0 WHEN 0 THEN 1 ELSE 2 END, domain ASC,')

  Page = many <<~SQL
    SELECT {columns} FROM domain_blocks
    WHERE TRUE /*before*/ /*after_min*/ /*after_since*/
    ORDER BY id /*direction*/
    LIMIT :limit
  SQL

  Page.optional(:before, 'AND id < :max_id')
    .optional(:after_min, 'AND id > :min_id')
    .optional(:after_since, 'AND id > :since_id')
    .optional(:descending, direction: 'DESC')
    .optional(:ascending, direction: 'ASC')

  Insert = one <<~SQL
    INSERT INTO domain_blocks (domain, obfuscate, private_comment, public_comment, reject_media,
                               reject_reports, severity, moderation_subscription_id, created_at, updated_at)
    VALUES (:domain, :obfuscate, :private_comment, :public_comment, :reject_media,
            :reject_reports, :severity, :moderation_subscription_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE domain_blocks
    SET domain = :domain, obfuscate = :obfuscate, private_comment = :private_comment,
        public_comment = :public_comment, reject_media = :reject_media, reject_reports = :reject_reports,
        severity = :severity, moderation_subscription_id = :moderation_subscription_id, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM domain_blocks WHERE id = :id'
end
