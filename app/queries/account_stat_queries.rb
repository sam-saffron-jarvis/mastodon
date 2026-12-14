# frozen_string_literal: true

module AccountStatQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(s) AS attributes FROM account_stats s WHERE s.id = :id LIMIT 1'
  FindByAccountId = one 'SELECT to_jsonb(s) AS attributes FROM account_stats s WHERE s.account_id = :account_id LIMIT 1'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(s) AS attributes FROM account_stats s
    WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*account_id*/ /*account_ids*/ /*last_status_null*/
      /*last_status_before*/ /*without_recent_activity*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND s.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:account_id, 'AND s.account_id = :account_id')
    .optional(:account_ids, 'AND s.account_id = ANY(:account_ids::bigint[])')
    .optional(:last_status_null, 'AND s.last_status_at IS NULL')
    .optional(:last_status_before, 'AND s.last_status_at < :cutoff')
    .optional(:without_recent_activity, 'AND (s.last_status_at IS NULL OR s.last_status_at < :cutoff)')
    .optional(:recent, order: 'ORDER BY s.last_status_at DESC NULLS LAST, s.account_id DESC')
    .optional(:by_id_asc, order: 'ORDER BY s.id ASC')
    .optional(:by_id_desc, order: 'ORDER BY s.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Count = value 'SELECT count(*) FROM account_stats s'
  Insert = one <<~SQL.squish
    INSERT INTO account_stats (account_id, followers_count, following_count, last_status_at, statuses_count, created_at, updated_at)
    VALUES (:account_id, :followers_count, :following_count, :last_status_at, :statuses_count, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL.squish
    INSERT INTO account_stats (id, account_id, followers_count, following_count, last_status_at, statuses_count, created_at, updated_at)
    VALUES (:id, :account_id, :followers_count, :following_count, :last_status_at, :statuses_count, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL.squish
    UPDATE account_stats SET account_id = :account_id, followers_count = :followers_count,
      following_count = :following_count, last_status_at = :last_status_at,
      statuses_count = :statuses_count, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM account_stats WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM account_stats WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM account_stats WHERE account_id = :account_id'
  UpsertStatusesCount = one <<~SQL.squish
    INSERT INTO account_stats (account_id, statuses_count, last_status_at, created_at, updated_at)
    VALUES (:account_id, GREATEST(:delta, 0), CASE WHEN :delta > 0 THEN :status_created_at::timestamp ELSE NULL END, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET statuses_count = account_stats.statuses_count + :delta,
        last_status_at = CASE WHEN :delta > 0 THEN GREATEST(account_stats.last_status_at, EXCLUDED.last_status_at) ELSE account_stats.last_status_at END,
        updated_at = CURRENT_TIMESTAMP
    RETURNING id, account_id, followers_count, following_count, statuses_count, last_status_at, created_at, updated_at
  SQL
  UpsertFollowingCount = one <<~SQL.squish
    INSERT INTO account_stats (account_id, following_count, created_at, updated_at)
    VALUES (:account_id, GREATEST(:delta, 0), CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET following_count = account_stats.following_count + :delta, updated_at = CURRENT_TIMESTAMP
    RETURNING id, account_id, followers_count, following_count, statuses_count, last_status_at, created_at, updated_at
  SQL
  UpsertFollowersCount = one <<~SQL.squish
    INSERT INTO account_stats (account_id, followers_count, created_at, updated_at)
    VALUES (:account_id, GREATEST(:delta, 0), CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    ON CONFLICT (account_id) DO UPDATE
    SET followers_count = account_stats.followers_count + :delta, updated_at = CURRENT_TIMESTAMP
    RETURNING id, account_id, followers_count, following_count, statuses_count, last_status_at, created_at, updated_at
  SQL
end
