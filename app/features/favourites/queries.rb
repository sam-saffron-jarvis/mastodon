# frozen_string_literal: true

module Favourites
  module Queries
    extend Qsql::Queries

    fragment :columns, 'id, account_id, status_id, created_at'

    Find = one <<~SQL
      SELECT {columns} FROM favourites WHERE account_id = :account_id AND status_id = :status_id LIMIT 1
    SQL

    Exists = value <<~SQL
      SELECT EXISTS (SELECT 1 FROM favourites WHERE account_id = :account_id AND status_id = :status_id)
    SQL

    ById = one 'SELECT {columns} FROM favourites WHERE id = :id'
    ByIds = many 'SELECT {columns} FROM favourites WHERE id = ANY(:ids::bigint[])'
    Last = one 'SELECT {columns} FROM favourites ORDER BY id DESC LIMIT 1'

    StatusIds = many <<~SQL
      SELECT status_id FROM favourites WHERE account_id = :account_id AND status_id = ANY(:status_ids::bigint[])
    SQL

    AccountIds = many 'SELECT account_id FROM favourites WHERE status_id = :status_id'
    Count = value 'SELECT COUNT(*) FROM favourites WHERE status_id = :status_id'
    RecentCount = value 'SELECT COUNT(*) FROM favourites WHERE status_id = :status_id AND created_at >= :since'

    LocalAccountIds = many <<~SQL
      SELECT f.account_id FROM favourites f JOIN accounts a ON a.id = f.account_id
      WHERE f.status_id = :status_id AND a.domain IS NULL
    SQL

    fragment :personal_page, <<~SQL
      FROM favourites f
      JOIN statuses s ON s.id = f.status_id AND s.deleted_at IS NULL
      WHERE f.account_id = :account_id
    SQL

    # Keep present cursor bounds usable by the account_id/id index in generic plans.
    PageDown = many 'SELECT f.id AS favourite_cursor, s.* {personal_page} /*before*/ /*after*/ ORDER BY f.id DESC LIMIT :limit'
    PageDown.optional(:before, 'AND f.id < :max_id').optional(:after, 'AND f.id > :lower_id')

    PageUp = many 'SELECT f.id AS favourite_cursor, s.* {personal_page} /*before*/ /*after*/ ORDER BY f.id ASC LIMIT :limit'
    PageUp.optional(:before, 'AND f.id < :max_id').optional(:after, 'AND f.id > :lower_id')

    Insert = one <<~SQL
      INSERT INTO favourites (account_id, status_id, created_at, updated_at)
      SELECT :account_id, :status_id, :now, :now
      WHERE NOT EXISTS (SELECT 1 FROM favourites WHERE account_id = :account_id AND status_id = :status_id)
      RETURNING {columns}
    SQL

    Lock = one <<~SQL
      SELECT {columns} FROM favourites
      WHERE account_id = :account_id AND status_id = :status_id AND (:id::bigint IS NULL OR id = :id)
      FOR UPDATE
    SQL
    Delete = exec 'DELETE FROM favourites WHERE id = :id'

    ByStatus = many 'SELECT {columns} FROM favourites WHERE status_id = :status_id'
    AccountBatch = many <<~SQL
      SELECT {columns} FROM favourites
      WHERE account_id = :account_id AND (NOT :has_after::boolean OR id > :after_id)
      ORDER BY id ASC LIMIT :limit
    SQL
    LocalBatch = many <<~SQL
      SELECT f.id, f.status_id FROM favourites f JOIN accounts a ON a.id = f.account_id
      WHERE a.domain IS NULL AND (NOT :has_after::boolean OR f.id > :after_id)
      ORDER BY f.id ASC LIMIT :limit
    SQL
    PurgeIds = column(<<~SQL)
      SELECT id FROM favourites WHERE account_id = :account_id /*after*/ ORDER BY id ASC LIMIT :limit
    SQL
    PurgeIds.optional(:after, 'AND id > :after_id')

    PurgeStatusIds = column 'SELECT status_id FROM favourites WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'
    Purge = exec 'DELETE FROM favourites WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'
    Reattribute = exec <<~SQL
      UPDATE favourites SET account_id = :account_id, updated_at = :now
      WHERE id = :id AND account_id = :old_account_id
    SQL

    fragment :next_favourites_count, 'GREATEST(GREATEST(stat.favourites_count, 0) + :delta::bigint, 0)'
    fragment :next_untrusted_favourites, <<~SQL
      CASE WHEN stat.untrusted_favourites_count IS NOT NULL THEN
        LEAST(GREATEST(LEAST(GREATEST(stat.untrusted_favourites_count, -1), :cap::bigint + 1)
          + CASE WHEN :local::boolean THEN 0 ELSE :delta END, 0), :cap)
      END
    SQL
    fragment :next_untrusted_reblogs, <<~SQL
      CASE WHEN stat.untrusted_reblogs_count IS NOT NULL THEN
        LEAST(GREATEST(stat.untrusted_reblogs_count, 0), :cap::bigint)
      END
    SQL
    fragment :change_stat, <<~SQL
      SET favourites_count = {next_favourites_count}, untrusted_favourites_count = {next_untrusted_favourites},
          untrusted_reblogs_count = {next_untrusted_reblogs}, updated_at = :now
    SQL
    fragment :stat_changed, <<~SQL
      (stat.favourites_count, stat.untrusted_favourites_count, stat.untrusted_reblogs_count) IS DISTINCT FROM
      ({next_favourites_count}, {next_untrusted_favourites}, {next_untrusted_reblogs})
    SQL

    # Only an absent row can reach INSERT, so existing stats do not consume a
    # sequence value (including no-op decrements). ON CONFLICT handles a first
    # writer that wasn't visible to this statement's snapshot. Both update paths
    # calculate against the current locked tuple, not a cached count in Ruby.
    ChangeStat = exec <<~SQL
      WITH updated AS (
        UPDATE status_stats stat {change_stat} WHERE stat.status_id = :status_id AND {stat_changed}
      )
      INSERT INTO status_stats AS stat (status_id, favourites_count, created_at, updated_at)
      SELECT :status_id, GREATEST(:delta, 0), :now, :now
      WHERE NOT EXISTS (SELECT 1 FROM status_stats WHERE status_id = :status_id)
      ON CONFLICT (status_id) DO UPDATE {change_stat} WHERE {stat_changed}
    SQL
  end
end
