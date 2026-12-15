# frozen_string_literal: true

module PreviewCardProviderQueries
  extend Qsql::Queries

  MatchingDomain = one <<~SQL
    SELECT * FROM preview_card_providers WHERE domain = ANY(:domains::text[])
    ORDER BY CHAR_LENGTH(domain) DESC LIMIT 1
  SQL

  ByIds = many 'SELECT * FROM preview_card_providers WHERE id = ANY(:ids::bigint[])'
  DomainTaken = value 'SELECT EXISTS (SELECT 1 FROM preview_card_providers WHERE domain = :domain AND id IS DISTINCT FROM :id::bigint)'

  fragment :review_filter, <<~SQL
    WHERE CASE :status::text
      WHEN 'trendable' THEN trendable IS TRUE
      WHEN 'not_trendable' THEN trendable IS FALSE
      WHEN 'reviewed' THEN reviewed_at IS NOT NULL
      WHEN 'unreviewed' THEN reviewed_at IS NULL
      ELSE TRUE
    END
  SQL

  Filtered = many <<~SQL
    SELECT * FROM preview_card_providers {review_filter} ORDER BY domain ASC /*page*/
  SQL
  Filtered.optional(:page, 'LIMIT :limit OFFSET :offset')
  CountFiltered = value 'SELECT COUNT(*) FROM preview_card_providers {review_filter}'

  AdminCursor = many <<~SQL
    SELECT * FROM preview_card_providers WHERE TRUE /*before*/ /*after*/ ORDER BY id /*direction*/ LIMIT :limit
  SQL
  AdminCursor.optional(:before, 'AND id < :max_id')
    .optional(:after, 'AND id > :after_id')
    .optional(:ascending, direction: 'ASC')
    .optional(:descending, direction: 'DESC')

  ReviewMany = exec <<~SQL
    UPDATE preview_card_providers SET trendable = :trendable, reviewed_at = :reviewed_at WHERE id = ANY(:ids::bigint[])
  SQL

  ReviewOne = one <<~SQL
    UPDATE preview_card_providers SET trendable = :trendable, reviewed_at = :reviewed_at, updated_at = :reviewed_at
    WHERE id = :id RETURNING trendable, reviewed_at, updated_at
  SQL
end
