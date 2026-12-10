# frozen_string_literal: true

module FavouriteQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, status_id, created_at'

  Find = one <<~SQL.squish
    SELECT {columns} FROM favourites WHERE account_id = :account_id AND status_id = :status_id LIMIT 1
  SQL

  Exists = value <<~SQL.squish
    SELECT EXISTS (SELECT 1 FROM favourites WHERE account_id = :account_id AND status_id = :status_id)
  SQL

  ById = one 'SELECT {columns} FROM favourites WHERE id = :id'
  ByIds = many 'SELECT {columns} FROM favourites WHERE id = ANY(:ids::bigint[])'
  Last = one 'SELECT {columns} FROM favourites ORDER BY id DESC LIMIT 1'

  StatusIds = many <<~SQL.squish
    SELECT status_id FROM favourites WHERE account_id = :account_id AND status_id = ANY(:status_ids::bigint[])
  SQL

  AccountIds = many 'SELECT account_id FROM favourites WHERE status_id = :status_id'
  Count = value 'SELECT COUNT(*) FROM favourites WHERE status_id = :status_id'
  RecentCount = value 'SELECT COUNT(*) FROM favourites WHERE status_id = :status_id AND created_at >= :since'

  LocalAccountIds = many <<~SQL.squish
    SELECT f.account_id FROM favourites f JOIN accounts a ON a.id = f.account_id
    WHERE f.status_id = :status_id AND a.domain IS NULL
  SQL

  fragment :personal_page, <<~SQL.squish
    FROM favourites f
    JOIN statuses s ON s.id = f.status_id AND s.deleted_at IS NULL
    WHERE f.account_id = :account_id
  SQL

  # Keep present cursor bounds usable by the account_id/id index in generic plans.
  PageDown = many 'SELECT f.id AS favourite_cursor, s.* {personal_page} /*before*/ /*after*/ ORDER BY f.id DESC LIMIT :limit'
  PageDown.optional(:before, 'AND f.id < :max_id').optional(:after, 'AND f.id > :lower_id')

  PageUp = many 'SELECT f.id AS favourite_cursor, s.* {personal_page} /*before*/ /*after*/ ORDER BY f.id ASC LIMIT :limit'
  PageUp.optional(:before, 'AND f.id < :max_id').optional(:after, 'AND f.id > :lower_id')

  fragment :standalone_root, <<~SQL.squish
    author.domain IS NULL AND s.deleted_at IS NULL AND (s.local OR s.uri IS NULL) AND s.visibility = 0
    AND NOT s.sensitive AND s.spoiler_text = ''
    AND s.reblog_of_id IS NULL AND s.in_reply_to_id IS NULL AND s.in_reply_to_account_id IS NULL AND NOT s.reply AND s.poll_id IS NULL
  SQL

  fragment :standalone_associations, <<~SQL.squish
    NOT EXISTS (SELECT 1 FROM media_attachments WHERE status_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM mentions WHERE status_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM statuses_tags WHERE status_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM tagged_objects WHERE status_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM preview_cards_statuses WHERE status_id = s.id)
    AND NOT EXISTS (SELECT 1 FROM quotes WHERE status_id = s.id)
  SQL

  # Select the kept Status.find row even when it cannot take the standalone lane.
  # Structural eligibility does not preload the author or any policy inputs.
  WriteRoot = one <<~SQL.squish
    SELECT s.*, CASE
      WHEN author.id <> -99 AND {standalone_root} THEN ({standalone_associations})
      ELSE FALSE
    END AS standalone_eligible
    FROM statuses s LEFT JOIN accounts author ON author.id = s.account_id
    WHERE s.id = :id AND s.deleted_at IS NULL
  SQL

  ViewerlessShow = one 'SELECT * FROM statuses WHERE id = :id AND deleted_at IS NULL'
  ViewerlessStatus = Qsql::Rails.hydrate(ViewerlessShow, 'Status')

  ShowAuthor = one <<~SQL.squish
    SELECT to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
        'attribution_domains', a.attribution_domains::text) AS attributes
    FROM accounts a WHERE a.id = :id
  SQL

  ShowBlocked = value <<~SQL.squish
    SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = :author_id AND target_account_id = :viewer_id)
  SQL

  WritePolicy = one <<~SQL.squish
    SELECT EXISTS (SELECT 1 FROM blocks WHERE account_id = :author_id AND target_account_id = :viewer_id) AS blocked_by_author,
           EXISTS (SELECT 1 FROM blocks WHERE account_id = :viewer_id AND target_account_id = :author_id) AS blocking_author
  SQL

  TrendQuoteExists = value 'SELECT EXISTS (SELECT 1 FROM quotes WHERE status_id = :id)'

  # These associations are read after all create effects. Do not use the
  # absence checks that admitted the write as the response snapshot.
  WriteRenderInputs = one <<~SQL.squish
    SELECT to_jsonb(st) AS status_stat, to_jsonb(ast) AS account_stat,
           row_to_json(author_user) AS author_user, to_jsonb(role) AS author_role,
           to_jsonb(c) AS conversation,
           CASE WHEN app.id IS NOT NULL THEN json_build_object('id', app.id, 'name', app.name, 'website', app.website) END AS application
    FROM (SELECT :id::bigint AS id, :author_id::bigint AS account_id) s
    LEFT JOIN status_stats st ON st.status_id = s.id
    LEFT JOIN account_stats ast ON ast.account_id = s.account_id
    LEFT JOIN LATERAL (
      SELECT id, account_id, role_id, settings FROM users WHERE account_id = s.account_id LIMIT 1
    ) author_user ON TRUE
    LEFT JOIN user_roles role ON role.id = author_user.role_id
    LEFT JOIN conversations c ON c.id = :conversation_id
    LEFT JOIN oauth_applications app ON app.id = :application_id
    WHERE {standalone_associations}
  SQL

  # Keep admission and the raw-key lookup in one read. No row means the
  # target is unsupported; a row with a NULL favourite id is a plain-root miss.
  FindStandalone = one <<~SQL.squish
    SELECT f.id, f.account_id, f.status_id, f.created_at
    FROM statuses s JOIN accounts author ON author.id = s.account_id
    LEFT JOIN favourites f ON f.status_id = s.id AND f.account_id = :account_id
    WHERE s.id = :status_id AND author.id = :author_id AND {standalone_root} AND {standalone_associations}
  SQL

  Insert = one <<~SQL.squish
    INSERT INTO favourites (account_id, status_id, created_at, updated_at)
    SELECT :account_id, :status_id, :now, :now
    WHERE NOT EXISTS (SELECT 1 FROM favourites WHERE account_id = :account_id AND status_id = :status_id)
    RETURNING {columns}
  SQL

  Lock = value 'SELECT id FROM favourites WHERE id = :id FOR UPDATE'
  Delete = exec 'DELETE FROM favourites WHERE id = :id'

  ByStatus = many 'SELECT {columns} FROM favourites WHERE status_id = :status_id'
  AccountBatch = many <<~SQL.squish
    SELECT {columns} FROM favourites
    WHERE account_id = :account_id AND (NOT :has_after::boolean OR id > :after_id)
    ORDER BY id ASC LIMIT :limit
  SQL
  LocalBatch = many <<~SQL.squish
    SELECT f.id, f.status_id FROM favourites f JOIN accounts a ON a.id = f.account_id
    WHERE a.domain IS NULL AND (NOT :has_after::boolean OR f.id > :after_id)
    ORDER BY f.id ASC LIMIT :limit
  SQL
  PurgeIds = column(<<~SQL.squish)
    SELECT id FROM favourites WHERE account_id = :account_id /*after*/ ORDER BY id ASC LIMIT :limit
  SQL
  PurgeIds.optional(:after, 'AND id > :after_id')

  PurgeStatusIds = column 'SELECT status_id FROM favourites WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'
  Purge = exec 'DELETE FROM favourites WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'
  Reattribute = exec <<~SQL.squish
    UPDATE favourites SET account_id = :account_id, updated_at = :now
    WHERE id = :id AND account_id = :old_account_id
  SQL

  fragment :next_favourites_count, 'GREATEST(GREATEST(stat.favourites_count, 0) + :delta::bigint, 0)'
  fragment :next_untrusted_favourites, <<~SQL.squish
    CASE WHEN stat.untrusted_favourites_count IS NOT NULL THEN
      LEAST(GREATEST(LEAST(GREATEST(stat.untrusted_favourites_count, -1), :cap::bigint + 1)
        + CASE WHEN :local::boolean THEN 0 ELSE :delta END, 0), :cap)
    END
  SQL
  fragment :next_untrusted_reblogs, <<~SQL.squish
    CASE WHEN stat.untrusted_reblogs_count IS NOT NULL THEN
      LEAST(GREATEST(stat.untrusted_reblogs_count, 0), :cap::bigint)
    END
  SQL
  fragment :change_stat, <<~SQL.squish
    SET favourites_count = {next_favourites_count}, untrusted_favourites_count = {next_untrusted_favourites},
        untrusted_reblogs_count = {next_untrusted_reblogs}, updated_at = :now
  SQL
  fragment :stat_changed, <<~SQL.squish
    (stat.favourites_count, stat.untrusted_favourites_count, stat.untrusted_reblogs_count) IS DISTINCT FROM
    ({next_favourites_count}, {next_untrusted_favourites}, {next_untrusted_reblogs})
  SQL

  # Only an absent row can reach INSERT, so existing stats do not consume a
  # sequence value (including no-op decrements). ON CONFLICT handles a first
  # writer that wasn't visible to this statement's snapshot. Both update paths
  # calculate against the current locked tuple, not a cached count in Ruby.
  ChangeStat = exec <<~SQL.squish
    WITH updated AS (
      UPDATE status_stats stat {change_stat} WHERE stat.status_id = :status_id AND {stat_changed}
    )
    INSERT INTO status_stats AS stat (status_id, favourites_count, created_at, updated_at)
    SELECT :status_id, GREATEST(:delta, 0), :now, :now
    WHERE NOT EXISTS (SELECT 1 FROM status_stats WHERE status_id = :status_id)
    ON CONFLICT (status_id) DO UPDATE {change_stat} WHERE {stat_changed}
  SQL
end
