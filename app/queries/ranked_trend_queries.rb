# frozen_string_literal: true

module RankedTrendQueries
  extend Qsql::Queries

  ExistingStatuses = many <<~SQL
    SELECT statuses.* FROM statuses
    JOIN status_trends ON status_trends.status_id = statuses.id
    WHERE statuses.deleted_at IS NULL AND statuses.id > :after_id
    ORDER BY statuses.id LIMIT :limit
  SQL

  ExistingTags = many <<~SQL
    SELECT tags.* FROM tags
    WHERE tags.id > :after_id AND EXISTS (SELECT 1 FROM tag_trends WHERE tag_trends.tag_id = tags.id)
    ORDER BY tags.id LIMIT :limit
  SQL

  ExistingLinks = many <<~SQL
    SELECT preview_cards.* FROM preview_cards
    JOIN preview_card_trends ON preview_card_trends.preview_card_id = preview_cards.id
    WHERE preview_cards.id > :after_id
    ORDER BY preview_cards.id LIMIT :limit
  SQL

  UpsertStatuses = exec <<~SQL
    INSERT INTO status_trends (status_id, account_id, score, language, allowed)
    SELECT * FROM unnest(:ids::bigint[], :account_ids::bigint[], :scores::float8[], :languages::text[], :allowed::boolean[])
    ON CONFLICT (status_id) DO UPDATE SET account_id = EXCLUDED.account_id, score = EXCLUDED.score,
      language = EXCLUDED.language, allowed = EXCLUDED.allowed
  SQL

  UpsertTags = exec <<~SQL
    INSERT INTO tag_trends (tag_id, score, allowed, language)
    SELECT id, score, allowed, '' FROM unnest(:ids::bigint[], :scores::float8[], :allowed::boolean[]) AS tags(id, score, allowed)
    ON CONFLICT (tag_id, language) DO UPDATE SET score = EXCLUDED.score, allowed = EXCLUDED.allowed
  SQL

  UpsertLinks = exec <<~SQL
    INSERT INTO preview_card_trends (preview_card_id, score, language, allowed)
    SELECT * FROM unnest(:ids::bigint[], :scores::float8[], :languages::text[], :allowed::boolean[])
    ON CONFLICT (preview_card_id) DO UPDATE SET score = EXCLUDED.score,
      language = EXCLUDED.language, allowed = EXCLUDED.allowed
  SQL

  DeleteStatuses = exec 'DELETE FROM status_trends WHERE status_id = ANY(:ids::bigint[])'
  DeleteTags = exec 'DELETE FROM tag_trends WHERE tag_id = ANY(:ids::bigint[])'
  DeleteLinks = exec 'DELETE FROM preview_card_trends WHERE preview_card_id = ANY(:ids::bigint[])'

  RecalculateStatusRanks = exec <<~SQL
    UPDATE status_trends SET rank = ranked.position
    FROM (SELECT id, row_number() OVER (PARTITION BY language ORDER BY score DESC, id DESC) AS position FROM status_trends) ranked
    WHERE status_trends.id = ranked.id AND status_trends.rank <> ranked.position
  SQL

  RecalculateTagRanks = exec <<~SQL
    UPDATE tag_trends SET rank = ranked.position
    FROM (SELECT id, row_number() OVER (PARTITION BY language ORDER BY score DESC, id DESC) AS position FROM tag_trends) ranked
    WHERE tag_trends.id = ranked.id AND tag_trends.rank <> ranked.position
  SQL

  RecalculateLinkRanks = exec <<~SQL
    UPDATE preview_card_trends SET rank = ranked.position
    FROM (SELECT id, row_number() OVER (PARTITION BY language ORDER BY score DESC, id DESC) AS position FROM preview_card_trends) ranked
    WHERE preview_card_trends.id = ranked.id AND preview_card_trends.rank <> ranked.position
  SQL

  StatusLocales = many 'SELECT DISTINCT language FROM status_trends'
  StatusRankOrder = many 'SELECT * FROM status_trends WHERE TRUE /*cutoff*/ ORDER BY rank DESC, id DESC'
  StatusRankOrder.optional(:cutoff, 'AND rank <= :rank')

  TagLocales = many 'SELECT DISTINCT language FROM tag_trends'
  TagRankOrder = many 'SELECT * FROM tag_trends WHERE TRUE /*cutoff*/ ORDER BY rank DESC, id DESC'
  TagRankOrder.optional(:cutoff, 'AND rank <= :rank')

  LinkLocales = many 'SELECT DISTINCT language FROM preview_card_trends'
  LinkRankOrder = many 'SELECT * FROM preview_card_trends WHERE TRUE /*cutoff*/ ORDER BY rank DESC, id DESC'
  LinkRankOrder.optional(:cutoff, 'AND rank <= :rank')

  StatusesNeedingReview = many <<~SQL
    SELECT statuses.* FROM status_trends AS candidate
    JOIN statuses ON statuses.id = candidate.status_id AND statuses.deleted_at IS NULL
    WHERE NOT candidate.allowed AND candidate.score > COALESCE((
      SELECT score FROM status_trends
      WHERE allowed AND language IS NOT DISTINCT FROM candidate.language AND rank <= :review_threshold
      ORDER BY rank DESC LIMIT 1
    ), 0)
  SQL

  TagsNeedingReview = many <<~SQL
    SELECT tags.* FROM tag_trends AS candidate
    JOIN tags ON tags.id = candidate.tag_id
    WHERE NOT candidate.allowed AND candidate.score > COALESCE((
      SELECT score FROM tag_trends WHERE allowed AND rank <= :review_threshold ORDER BY rank DESC LIMIT 1
    ), 0)
  SQL

  LinksNeedingReview = many <<~SQL
    SELECT preview_cards.* FROM preview_card_trends AS candidate
    JOIN preview_cards ON preview_cards.id = candidate.preview_card_id
    WHERE NOT candidate.allowed AND candidate.score > COALESCE((
      SELECT score FROM preview_card_trends
      WHERE allowed AND language IS NOT DISTINCT FROM candidate.language AND rank <= :review_threshold
      ORDER BY rank DESC LIMIT 1
    ), 0)
  SQL

  RequestProviderReview = exec <<~SQL
    UPDATE preview_card_providers SET requested_review_at = :at_time, updated_at = :at_time WHERE id = :id
  SQL

  UpdateTagPeak = exec 'UPDATE tags SET max_score = :score, max_score_at = :at_time WHERE id = :id'
  UpdateLinkPeak = exec 'UPDATE preview_cards SET max_score = :score, max_score_at = :at_time WHERE id = :id'
end
