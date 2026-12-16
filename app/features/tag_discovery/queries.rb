# frozen_string_literal: true

module TagDiscovery
  module Queries
    extend Qsql::Queries

    RecentUsage = many <<~SQL
      WITH recent_posts AS (
        SELECT id FROM statuses WHERE account_id = :account_id AND deleted_at IS NULL AND id >= :min_id
        ORDER BY id DESC LIMIT :scan_limit
      )
      SELECT t.* FROM recent_posts p JOIN statuses_tags st ON st.status_id = p.id
      JOIN tags t ON t.id = st.tag_id
      WHERE TRUE /*exclude_featured*/
      GROUP BY t.id /*repeated_only*/
      ORDER BY COUNT(*) DESC, t.id DESC /*result_limit*/
    SQL
    RecentUsage.optional(:suggestions,
                         exclude_featured: 'AND NOT EXISTS (SELECT 1 FROM featured_tags WHERE account_id = :account_id AND tag_id = t.id)',
                         repeated_only: 'HAVING COUNT(*) > 1', result_limit: 'LIMIT :limit')

    IndexDocuments = many <<~SQL
      SELECT * FROM tags WHERE listable IS NOT FALSE /*after*/ ORDER BY id ASC /*limit*/
    SQL
    IndexDocuments.optional(:after, 'AND id > :after_id').optional(:limit, 'LIMIT :limit')
  end
end
