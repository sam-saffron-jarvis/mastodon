# frozen_string_literal: true

module MediaMaintenance
  module Queries
    extend Qsql::Queries

    fragment :orphaned, <<~SQL
      FROM media_attachments WHERE status_id IS NULL AND scheduled_status_id IS NULL AND created_at < :before
    SQL
    OrphanCount = value 'SELECT COUNT(*) {orphaned}'
    OrphanBatch = many 'SELECT * {orphaned} /*after*/ ORDER BY id LIMIT :limit'
    OrphanBatch.optional(:after, 'AND id > :after_id')

    fragment :cached_remote, <<~SQL
      FROM media_attachments m WHERE m.remote_url <> '' AND m.file_file_name IS NOT NULL AND m.created_at < :before
    SQL
    WITHOUT_LOCAL_INTERACTIONS = <<~SQL.freeze
        AND NOT EXISTS (SELECT 1 FROM favourites f JOIN accounts a ON a.id = f.account_id
          WHERE f.status_id = m.status_id AND a.domain IS NULL)
        AND NOT EXISTS (SELECT 1 FROM bookmarks b WHERE b.status_id = m.status_id)
        AND NOT EXISTS (SELECT 1 FROM statuses s
          WHERE s.in_reply_to_id = m.status_id AND s.deleted_at IS NULL AND (s.local OR s.uri IS NULL))
        AND NOT EXISTS (SELECT 1 FROM statuses s
          WHERE s.reblog_of_id = m.status_id AND s.deleted_at IS NULL AND (s.local OR s.uri IS NULL))
        AND NOT EXISTS (SELECT 1 FROM quotes q JOIN statuses s ON s.id = q.status_id
          WHERE q.quoted_status_id = m.status_id AND s.deleted_at IS NULL AND (s.local OR s.uri IS NULL))
        AND NOT EXISTS (SELECT 1 FROM quotes q JOIN statuses s ON s.id = q.quoted_status_id
          WHERE q.status_id = m.status_id AND s.deleted_at IS NULL AND (s.local OR s.uri IS NULL))
    SQL
    CachedPruneCount = value 'SELECT COUNT(*) {cached_remote} /*interactions*/'
    CachedPruneBatch = many 'SELECT m.* {cached_remote} /*interactions*/ /*after*/ ORDER BY m.id LIMIT :limit'
    [CachedPruneCount, CachedPruneBatch].each { |query| query.optional(:keep_interacted, interactions: WITHOUT_LOCAL_INTERACTIONS) }
    CachedPruneBatch.optional(:after, 'AND m.id > :after_id')

    ExpiredCacheBatch = many <<~SQL
      SELECT m.* {cached_remote} AND m.updated_at < :updated_before /*after*/ ORDER BY m.id LIMIT :limit
    SQL
    ExpiredCacheBatch.optional(:after, 'AND m.id > :after_id')

    fragment :refresh_candidates, <<~SQL
      FROM media_attachments m WHERE TRUE /*source*/ /*oldest*/
    SQL
    RefreshCount = value 'SELECT COUNT(*) {refresh_candidates}'
    RefreshBatch = many 'SELECT m.* {refresh_candidates} /*after*/ ORDER BY m.id LIMIT :limit'
    [RefreshCount, RefreshBatch].each do |query|
      query.optional(:status, source: 'AND m.status_id = :status_id')
        .optional(:account, source: 'AND m.account_id = :account_id')
        .optional(:remote, source: "AND m.remote_url <> ''")
        .optional(:domain, source: <<~SQL)
          AND EXISTS (SELECT 1 FROM accounts a WHERE a.id = m.account_id
            AND (a.domain = :domain OR right(a.domain, length(:suffix)) = :suffix))
        SQL
        .optional(:oldest, 'AND m.id > :oldest_id')
    end
    RefreshBatch.optional(:after, 'AND m.id > :after_id')

    Usage = one <<~SQL
      SELECT COALESCE(SUM(COALESCE(m.file_file_size, 0) + COALESCE(m.thumbnail_file_size, 0)), 0) AS total,
        COALESCE(SUM(COALESCE(m.file_file_size, 0) + COALESCE(m.thumbnail_file_size, 0))
          FILTER (WHERE EXISTS (SELECT 1 FROM accounts a WHERE a.id = m.account_id AND a.domain IS NULL)), 0) AS local
      FROM media_attachments m
    SQL

    ProfileUsage = one <<~SQL
      SELECT COALESCE(SUM(avatar_file_size), 0) AS avatars,
        COALESCE(SUM(avatar_file_size) FILTER (WHERE domain IS NULL), 0) AS local_avatars,
        COALESCE(SUM(header_file_size), 0) AS headers,
        COALESCE(SUM(header_file_size) FILTER (WHERE domain IS NULL), 0) AS local_headers
      FROM accounts
    SQL

    fragment :stale_profiles, <<~SQL
      FROM accounts a WHERE a.domain IS NOT NULL
        AND a.last_webfingered_at <= :before AND a.updated_at <= :before
    SQL

    ProfileCount = value 'SELECT COUNT(*) {stale_profiles}'
    ProfileBatch = many <<~SQL
      SELECT a.id, to_jsonb(a) - 'private_key' || jsonb_build_object('also_known_as', a.also_known_as::text,
                                                                   'attribution_domains', a.attribution_domains::text) AS attributes
      {stale_profiles} /*after*/ ORDER BY a.id ASC LIMIT :limit
    SQL
    ProfileBatch.optional(:after, 'AND a.id > :after_id')

    ProfileHasFollows = value <<~SQL
      SELECT EXISTS (SELECT 1 FROM follows WHERE account_id = :account_id OR target_account_id = :account_id)
    SQL

    DeleteMany = exec 'DELETE FROM media_attachments WHERE id = ANY(:ids::bigint[])'
    ClearCachedFiles = exec <<~SQL
      UPDATE media_attachments SET file_file_name = NULL, file_content_type = NULL,
        file_file_size = NULL, file_updated_at = NULL, thumbnail_file_name = NULL,
        thumbnail_content_type = NULL, thumbnail_file_size = NULL, thumbnail_updated_at = NULL
      WHERE id = ANY(:ids::bigint[])
    SQL
  end
end
