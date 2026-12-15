# frozen_string_literal: true

module TrendReadQueries
  extend Qsql::Queries

  fragment :ranking, <<~SQL
    ORDER BY /*preferred_language*/ trend.score DESC, trend.id DESC LIMIT :limit OFFSET :offset
  SQL

  Tags = many <<~SQL
    SELECT tags.* FROM tag_trends trend JOIN tags ON tags.id = trend.tag_id
    WHERE TRUE /*allowed*/ {ranking}
  SQL

  Links = many <<~SQL
    SELECT cards.* FROM preview_card_trends trend JOIN preview_cards cards ON cards.id = trend.preview_card_id
    WHERE TRUE /*allowed*/ {ranking}
  SQL

  Statuses = many <<~SQL
    SELECT statuses.* FROM status_trends trend JOIN statuses ON statuses.id = trend.status_id
    WHERE statuses.deleted_at IS NULL /*allowed*/ /*excluded_accounts*/ /*excluded_domains*/ {ranking}
  SQL
  Statuses.optional(:excluded_accounts, 'AND statuses.account_id <> ALL(:account_ids::bigint[])')
  Statuses.optional(:excluded_domains, <<~SQL)
    AND NOT EXISTS (SELECT 1 FROM accounts a WHERE a.id = statuses.account_id AND a.domain = ANY(:domains::text[]))
  SQL

  [Tags, Links, Statuses].each do |query|
    query.optional(:allowed, 'AND trend.allowed IS TRUE')
      .optional(:preferred_language, 'CASE WHEN trend.language = ANY(:languages::text[]) THEN 1 ELSE 0 END DESC,')
  end
end
