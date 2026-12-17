# frozen_string_literal: true

module CounterRecount
  module Queries
    extend Qsql::Queries

    LocalAccountIds = column <<~SQL
      SELECT id FROM accounts WHERE domain IS NULL /*after*/ ORDER BY id LIMIT :limit
    SQL
    LocalAccountIds.optional(:after, 'AND id > :after_id')

    KeptStatusIds = column <<~SQL
      SELECT id FROM statuses WHERE deleted_at IS NULL /*after*/ ORDER BY id LIMIT :limit
    SQL
    KeptStatusIds.optional(:after, 'AND id > :after_id')

    # Recount does not reset the last-post time or replace a concurrent counter
    # adjustment that committed after the statement took its snapshot.
    RecountAccounts = exec <<~SQL
      WITH measured AS MATERIALIZED (
        SELECT a.id,
          (SELECT COUNT(*) FROM follows WHERE target_account_id = a.id) AS followers_count,
          (SELECT COUNT(*) FROM follows WHERE account_id = a.id) AS following_count,
          (SELECT COUNT(*) FROM statuses s WHERE s.account_id = a.id AND s.deleted_at IS NULL AND s.visibility <> 3) AS statuses_count,
          stats.xmin AS previous_version,
          COALESCE(stats.followers_count, 0) AS previous_followers,
          COALESCE(stats.following_count, 0) AS previous_following,
          COALESCE(stats.statuses_count, 0) AS previous_statuses
        FROM accounts a LEFT JOIN account_stats stats ON stats.account_id = a.id
        WHERE a.id = ANY(:ids::bigint[]) AND a.domain IS NULL
      )
      INSERT INTO account_stats (account_id, followers_count, following_count, statuses_count, created_at, updated_at)
      SELECT id, followers_count, following_count, statuses_count, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM measured
      WHERE (followers_count, following_count, statuses_count) IS DISTINCT FROM (previous_followers, previous_following, previous_statuses)
      ORDER BY id
      ON CONFLICT (account_id) DO UPDATE
      SET followers_count = EXCLUDED.followers_count, following_count = EXCLUDED.following_count,
          statuses_count = EXCLUDED.statuses_count, updated_at = CURRENT_TIMESTAMP
      WHERE EXISTS (SELECT 1 FROM measured WHERE id = EXCLUDED.account_id AND previous_version = account_stats.xmin)
    SQL

    RecountStatuses = exec <<~SQL
      WITH measured AS MATERIALIZED (
        SELECT s.id,
          (SELECT COUNT(*) FROM statuses r WHERE r.in_reply_to_id = s.id AND r.deleted_at IS NULL AND r.visibility <> 3) AS replies_count,
          (SELECT COUNT(*) FROM statuses r WHERE r.reblog_of_id = s.id AND r.deleted_at IS NULL) AS reblogs_count,
          (SELECT COUNT(*) FROM favourites WHERE status_id = s.id) AS favourites_count,
          (SELECT COUNT(*) FROM quotes WHERE quoted_status_id = s.id AND state = 1) AS quotes_count,
          stats.xmin AS previous_version,
          COALESCE(stats.replies_count, 0) AS previous_replies,
          COALESCE(stats.reblogs_count, 0) AS previous_reblogs,
          COALESCE(stats.favourites_count, 0) AS previous_favourites,
          COALESCE(stats.quotes_count, 0) AS previous_quotes
        FROM statuses s LEFT JOIN status_stats stats ON stats.status_id = s.id
        WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL
      )
      INSERT INTO status_stats (status_id, replies_count, reblogs_count, favourites_count, quotes_count, created_at, updated_at)
      SELECT id, replies_count, reblogs_count, favourites_count, quotes_count, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM measured
      WHERE (replies_count, reblogs_count, favourites_count, quotes_count)
         IS DISTINCT FROM (previous_replies, previous_reblogs, previous_favourites, previous_quotes)
      ORDER BY id
      ON CONFLICT (status_id) DO UPDATE
      SET replies_count = EXCLUDED.replies_count, reblogs_count = EXCLUDED.reblogs_count,
          favourites_count = EXCLUDED.favourites_count, quotes_count = EXCLUDED.quotes_count,
          updated_at = CURRENT_TIMESTAMP
      WHERE EXISTS (SELECT 1 FROM measured WHERE id = EXCLUDED.status_id AND previous_version = status_stats.xmin)
    SQL
  end
end
