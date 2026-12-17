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

  RequestProviderReview = one <<~SQL
    UPDATE preview_card_providers SET requested_review_at = :at_time, updated_at = :at_time
    WHERE id = :id AND requested_review_at IS NULL AND reviewed_at IS NULL AND trendable IS NOT TRUE
    RETURNING requested_review_at, updated_at
  SQL

  RequestTagReview = one <<~SQL
    UPDATE tags SET requested_review_at = :at_time, updated_at = :at_time
    WHERE id = :id AND requested_review_at IS NULL AND reviewed_at IS NULL
      AND NOT COALESCE(trendable, :trendable_by_default)
    RETURNING requested_review_at, updated_at
  SQL

  fragment :status_review_from, <<~SQL
    FROM statuses
    JOIN status_trends trend ON trend.status_id = statuses.id
    WHERE statuses.deleted_at IS NULL
      AND (:language::text IS NULL OR trend.language = :language)
      AND (NOT :allowed_only::boolean OR (trend.allowed AND NOT EXISTS (
        SELECT 1 FROM status_trends rival WHERE rival.account_id = trend.account_id AND rival.score > trend.score
      )))
  SQL

  CountStatusReview = value 'SELECT COUNT(*) {status_review_from}'
  PageStatusReview = many <<~SQL
    WITH page AS (
      SELECT statuses.*, to_jsonb(trend) AS trend_data, trend.score AS trend_score
      {status_review_from}
      ORDER BY trend.score DESC, statuses.id DESC LIMIT :limit OFFSET :offset
    )
    SELECT page.*, to_jsonb(accounts) - 'private_key' AS author_data, to_jsonb(status_stats) AS stat_data,
      (SELECT jsonb_agg(media_attachments ORDER BY media_attachments.id)
       FROM media_attachments WHERE media_attachments.status_id = page.id) AS media_data,
      (SELECT jsonb_agg(mentions ORDER BY mentions.id)
       FROM mentions WHERE mentions.status_id = page.id AND NOT mentions.silent) AS mention_data
    FROM page
    JOIN accounts ON accounts.id = page.account_id
    LEFT JOIN status_stats ON status_stats.status_id = page.id
    ORDER BY page.trend_score DESC, page.id DESC
  SQL

  fragment :tag_review_from, <<~SQL
    FROM tags
    JOIN LATERAL (
      SELECT tag_trends.* FROM tag_trends WHERE tag_id = tags.id AND (NOT :allowed_only::boolean OR allowed)
      ORDER BY score DESC, id DESC LIMIT 1
    ) trend ON TRUE
    WHERE CASE :review_status::text
      WHEN 'approved' THEN tags.trendable IS TRUE OR (tags.trendable IS NULL AND :trendable_by_default::boolean)
      WHEN 'rejected' THEN tags.trendable IS FALSE
      WHEN 'pending_review' THEN tags.reviewed_at IS NULL AND tags.requested_review_at IS NOT NULL
      ELSE TRUE
    END
  SQL

  CountTagReview = value 'SELECT COUNT(*) {tag_review_from}'
  PageTagReview = many <<~SQL
    SELECT tags.*, to_jsonb(trend) AS trend_data {tag_review_from}
    ORDER BY trend.score DESC, tags.id DESC LIMIT :limit OFFSET :offset
  SQL

  fragment :link_review_from, <<~SQL
    FROM preview_cards
    JOIN preview_card_trends trend ON trend.preview_card_id = preview_cards.id
    WHERE (:language::text IS NULL OR trend.language = :language)
      AND (NOT :allowed_only::boolean OR trend.allowed)
  SQL

  CountLinkReview = value 'SELECT COUNT(*) {link_review_from}'
  PageLinkReview = many <<~SQL
    SELECT preview_cards.*, to_jsonb(trend) AS trend_data {link_review_from}
    ORDER BY trend.score DESC, preview_cards.id DESC LIMIT :limit OFFSET :offset
  SQL

  ReviewPost = one <<~SQL
    UPDATE statuses SET trendable = :trendable, updated_at = :now WHERE id = :id AND deleted_at IS NULL RETURNING *
  SQL

  SetStatusTrendable = exec <<~SQL
    UPDATE statuses SET trendable = :trendable WHERE id = ANY(:ids::bigint[]) AND deleted_at IS NULL
  SQL

  ReviewTags = exec <<~SQL
    UPDATE tags SET trendable = :trendable, reviewed_at = :reviewed_at WHERE id = ANY(:ids::bigint[])
  SQL

  SetLinkTrendable = exec <<~SQL
    UPDATE preview_cards SET trendable = :trendable WHERE id = ANY(:ids::bigint[])
  SQL

  UpdateTagPeak = exec 'UPDATE tags SET max_score = :score, max_score_at = :at_time WHERE id = :id'
  UpdateLinkPeak = exec 'UPDATE preview_cards SET max_score = :score, max_score_at = :at_time WHERE id = :id'
end
