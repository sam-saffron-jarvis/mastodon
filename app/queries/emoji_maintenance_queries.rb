# frozen_string_literal: true

module EmojiMaintenanceQueries
  extend Qsql::Queries

  fragment :purge_filter, <<~SQL
    FROM custom_emojis e WHERE TRUE /*remote*/ /*outside_allowlist*/ /*domains*/ /*uris*/
  SQL

  PurgeCount = value 'SELECT COUNT(*) {purge_filter}'
  PurgeBatch = many 'SELECT e.* {purge_filter} AND e.id > :after_id ORDER BY e.id ASC LIMIT :limit'
  [PurgeCount, PurgeBatch].each do |query|
    query.optional(:remote, 'AND e.domain IS NOT NULL')
      .optional(:outside_allowlist, 'AND NOT EXISTS (SELECT 1 FROM domain_allows a WHERE a.domain = e.domain)')
      .optional(:domains, 'AND (e.domain = ANY(:domains::text[]) OR e.domain LIKE ANY(:subdomain_patterns::text[]))')
      .optional(:uris, 'AND e.uri LIKE ANY(:uri_patterns::text[])')
  end

  StorageUsage = one <<~SQL
    SELECT COALESCE(SUM(image_file_size), 0) AS total,
      COALESCE(SUM(image_file_size) FILTER (WHERE domain IS NULL), 0) AS local
    FROM custom_emojis
  SQL
end
