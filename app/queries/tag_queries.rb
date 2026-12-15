# frozen_string_literal: true

module TagQueries
  extend Qsql::Queries

  ListableByIds = many <<~SQL
    SELECT * FROM tags WHERE id = ANY(:ids::bigint[]) AND listable IS NOT FALSE
  SQL

  RecordStatusUsage = one <<~SQL
    UPDATE tags SET last_status_at = :status_time, updated_at = :updated_at
    WHERE id = :id AND (last_status_at IS NULL OR (last_status_at < :status_time AND last_status_at < :stale_before))
    RETURNING last_status_at, updated_at
  SQL

  CountByIds = value 'SELECT COUNT(*) FROM tags WHERE id = ANY(:ids::bigint[])'
  CountByNames = value 'SELECT COUNT(*) FROM tags WHERE lower(name) = ANY(:names::text[])'
  PreferredDuplicates = many <<~SQL
    SELECT * FROM tags WHERE id = ANY(:ids::bigint[])
    ORDER BY (usable::int + trendable::int + listable::int) DESC, id ASC
  SQL

  Search = many <<~SQL
    SELECT * FROM tags WHERE lower(name) LIKE lower(:pattern) /*listable*/ /*reviewed_or_exact*/
    ORDER BY LENGTH(name), name LIMIT :limit OFFSET :offset
  SQL
  Search.optional(:listable, 'AND listable IS NOT FALSE')
  Search.optional(:reviewed_or_exact, 'AND (reviewed_at IS NOT NULL OR lower(name) = lower(:term))')

  fragment :admin_filters, <<~SQL
    /*name*/ /*moderation*/
  SQL

  AdminList = many <<~SQL
    SELECT * FROM tags WHERE TRUE {admin_filters}
    ORDER BY /*sort_by_name*/ /*sort_by_creation*/ id /*direction*/ /*pagination*/
  SQL
  AdminCount = value 'SELECT COUNT(*) FROM tags WHERE TRUE {admin_filters}'
  [AdminList, AdminCount].each do |query|
    query.optional(:name, 'AND lower(name) LIKE lower(:pattern)')
      .optional(:reviewed, moderation: 'AND reviewed_at IS NOT NULL')
      .optional(:review_requested, moderation: 'AND reviewed_at IS NULL AND requested_review_at IS NOT NULL')
      .optional(:unreviewed, moderation: 'AND reviewed_at IS NULL')
      .optional(:trendable, moderation: 'AND trendable IS TRUE')
      .optional(:trendable_by_default, moderation: 'AND trendable IS NOT FALSE')
      .optional(:not_trendable, moderation: 'AND trendable IS FALSE')
      .optional(:usable, moderation: 'AND usable IS NOT FALSE')
      .optional(:not_usable, moderation: 'AND usable IS FALSE')
  end
  AdminList.optional(:by_name, sort_by_name: 'LENGTH(name), name,')
    .optional(:newest, sort_by_creation: 'created_at DESC,', direction: 'DESC')
    .optional(:oldest, sort_by_creation: 'created_at ASC,', direction: 'ASC')
    .optional(:page, pagination: 'LIMIT :limit OFFSET :offset')

  AdminCursor = many <<~SQL
    SELECT * FROM tags WHERE TRUE /*before*/ /*after*/ ORDER BY id /*direction*/ LIMIT :limit
  SQL
  AdminCursor.optional(:before, 'AND id < :max_id')
    .optional(:after, 'AND id > :after_id')
    .optional(:ascending, direction: 'ASC')
    .optional(:descending, direction: 'DESC')
end
