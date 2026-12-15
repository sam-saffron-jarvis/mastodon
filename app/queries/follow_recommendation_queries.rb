# frozen_string_literal: true

# Explicit SQL for the global follow recommendations table. FollowRecommendation
# is a plain ActiveModel value; every read, refresh and write is a named query.
module FollowRecommendationQueries
  extend Qsql::Queries

  TableExists = value <<~SQL
    SELECT to_regclass('global_follow_recommendations') IS NOT NULL AS present
  SQL

  Count = value 'SELECT COUNT(*) FROM global_follow_recommendations'

  Find = one <<~SQL
    SELECT r.account_id, r.rank, r.reason, r.stale
    FROM global_follow_recommendations r
    WHERE r.account_id = :account_id
    LIMIT 1
  SQL

  Rows = many <<~SQL
    SELECT r.account_id, r.rank, r.reason, r.stale
    FROM global_follow_recommendations r
    LEFT JOIN account_summaries s ON s.account_id = r.account_id
    WHERE (:account_id::bigint IS NULL OR r.account_id = :account_id::bigint)
      AND (cardinality(:account_ids::bigint[]) = 0 OR r.account_id = ANY(:account_ids::bigint[]))
      AND (:stale::boolean IS NULL OR r.stale = :stale::boolean)
      AND (NOT :unsupressed::boolean OR NOT EXISTS (
        SELECT 1 FROM follow_recommendation_suppressions fs
        WHERE fs.account_id = r.account_id
      ))
      AND (NOT :require_summary::boolean OR s.account_id IS NOT NULL)
    ORDER BY
      CASE WHEN :locale::varchar IS NOT NULL AND s.language = :locale::varchar THEN 0 ELSE 1 END ASC,
      CASE WHEN :order_rank_desc::boolean THEN r.rank END DESC NULLS LAST,
      r.account_id ASC
    LIMIT :limit OFFSET :offset
  SQL

  fragment :admin_candidates, <<~SQL.squish
    FROM global_follow_recommendations r
    JOIN accounts a ON a.id = r.account_id
    JOIN account_summaries summary ON summary.account_id = r.account_id
    WHERE NOT EXISTS (
      SELECT 1 FROM follow_recommendation_suppressions fs WHERE fs.account_id = r.account_id
    )
  SQL

  fragment :admin_suppressions, <<~SQL.squish
    FROM follow_recommendation_suppressions fs JOIN accounts a ON a.id = fs.account_id
  SQL

  AdminCandidateCount = value 'SELECT count(*) {admin_candidates}'
  AdminSuppressedCount = value 'SELECT count(*) {admin_suppressions}'

  AdminCandidates = many <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes,
      (SELECT to_jsonb(s) FROM account_stats s WHERE s.account_id = a.id) AS stat_attributes
    {admin_candidates}
    ORDER BY CASE WHEN summary.language IS NOT DISTINCT FROM :locale THEN 0 ELSE 1 END, r.rank DESC, r.account_id ASC
    LIMIT :limit OFFSET :offset
  SQL

  AdminSuppressed = many <<~SQL
    SELECT to_jsonb(a) - 'private_key' AS account_attributes,
      (SELECT to_jsonb(s) FROM account_stats s WHERE s.account_id = a.id) AS stat_attributes
    {admin_suppressions}
    ORDER BY fs.id DESC LIMIT :limit OFFSET :offset
  SQL

  Insert = one <<~SQL
    INSERT INTO global_follow_recommendations (account_id, rank, reason, stale)
    VALUES (:account_id, :rank, :reason::varchar[], :stale)
    RETURNING account_id, rank, reason, stale
  SQL

  Upsert = one <<~SQL
    INSERT INTO global_follow_recommendations (account_id, rank, reason, stale)
    VALUES (:account_id, :rank, :reason::varchar[], :stale)
    ON CONFLICT (account_id) DO UPDATE
    SET rank = EXCLUDED.rank, reason = EXCLUDED.reason, stale = EXCLUDED.stale
    RETURNING account_id, rank, reason, stale
  SQL

  MarkStale = exec 'UPDATE global_follow_recommendations SET stale = TRUE'

  Refresh = exec <<~SQL
    INSERT INTO global_follow_recommendations (account_id, rank, reason)
      SELECT
        account_id,
        sum(rank) AS rank,
        array_agg(reason) AS reason
      FROM (
        SELECT
          account_summaries.account_id AS account_id,
          count(follows.id) / (1.0 + count(follows.id)) AS rank,
          'most_followed' AS reason
        FROM follows
        INNER JOIN account_summaries ON account_summaries.account_id = follows.target_account_id
        INNER JOIN users ON users.account_id = follows.account_id
        WHERE users.current_sign_in_at >= (now() - interval '30 days')
          AND account_summaries.sensitive = 'f'
          AND NOT EXISTS (SELECT 1 FROM follow_recommendation_suppressions WHERE follow_recommendation_suppressions.account_id = follows.target_account_id)
        GROUP BY account_summaries.account_id
        HAVING count(follows.id) >= 5
        UNION ALL
        SELECT account_summaries.account_id AS account_id,
              sum(status_stats.reblogs_count + status_stats.favourites_count) / (1.0 + sum(status_stats.reblogs_count + status_stats.favourites_count)) AS rank,
              'most_interactions' AS reason
        FROM status_stats
        INNER JOIN statuses ON statuses.id = status_stats.status_id
        INNER JOIN account_summaries ON account_summaries.account_id = statuses.account_id
        WHERE statuses.id >= ((date_part('epoch', now() - interval '30 days') * 1000)::bigint << 16)
          AND statuses.deleted_at IS NULL
          AND account_summaries.sensitive = 'f'
          AND NOT EXISTS (SELECT 1 FROM follow_recommendation_suppressions WHERE follow_recommendation_suppressions.account_id = statuses.account_id)
        GROUP BY account_summaries.account_id
        HAVING sum(status_stats.reblogs_count + status_stats.favourites_count) >= 5
      ) t0
      GROUP BY account_id
      ORDER BY rank DESC
    ON CONFLICT (account_id) DO UPDATE SET rank = EXCLUDED.rank, reason = EXCLUDED.reason, stale = 'f'
  SQL

  DeleteStale = exec 'DELETE FROM global_follow_recommendations WHERE stale = TRUE'

  DeleteWhere = exec <<~SQL
    DELETE FROM global_follow_recommendations r
    WHERE (:account_id::bigint IS NULL OR r.account_id = :account_id::bigint)
      AND (cardinality(:account_ids::bigint[]) = 0 OR r.account_id = ANY(:account_ids::bigint[]))
      AND (:stale::boolean IS NULL OR r.stale = :stale::boolean)
  SQL
end
