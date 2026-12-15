# frozen_string_literal: true

module DomainPurgeQueries
  extend Qsql::Queries

  fragment :accounts, <<~SQL
    FROM accounts a WHERE a.domain IS NOT NULL /*outside_allowlist*/ /*domains*/ /*uris*/
  SQL

  AccountCount = value 'SELECT COUNT(*) {accounts}'
  AccountBatch = many <<~SQL
    SELECT a.id, to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                                 'attribution_domains', a.attribution_domains::text) AS attributes
    {accounts} AND a.id > :after_id ORDER BY a.id ASC LIMIT :limit
  SQL
  [AccountCount, AccountBatch].each do |query|
    query.optional(:outside_allowlist, 'AND NOT EXISTS (SELECT 1 FROM domain_allows allowed WHERE allowed.domain = a.domain)')
      .optional(:domains, 'AND (a.domain = ANY(:domains::text[]) OR a.domain LIKE ANY(:subdomain_patterns::text[]))')
      .optional(:uris, 'AND a.uri LIKE ANY(:uri_patterns::text[])')
  end
end
