# frozen_string_literal: true

module FilterCacheQueries
  extend Qsql::Queries

  fragment :active_filter, 'f.account_id = :account_id AND (f.expires_at IS NULL OR f.expires_at > :now)'

  fragment :cache_record, <<~SQL.squish
    f.id, f.account_id, f.action, f.context, f.created_at::text AS created_at,
    f.expires_at::text AS expires_at, f.phrase, f.updated_at::text AS updated_at
  SQL

  # Keep keyword-backed filters first, followed by status-only filters.
  Rules = many <<~SQL.squish
    SELECT {cache_record}, k.keyword, k.whole_word, NULL::bigint AS status_id
    FROM custom_filter_keywords k JOIN custom_filters f ON f.id = k.custom_filter_id
    WHERE {active_filter}
    UNION ALL
    SELECT {cache_record}, NULL::text, NULL::boolean, s.status_id
    FROM custom_filter_statuses s JOIN custom_filters f ON f.id = s.custom_filter_id
    WHERE {active_filter}
  SQL
  Rules.group_by(:id)
end
