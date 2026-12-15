# frozen_string_literal: true

module MediaAttachmentQueries
  extend Qsql::Queries

  FindOwned = one <<~SQL
    SELECT * FROM media_attachments WHERE id = :id AND account_id = :account_id /*not_posted*/
  SQL
  FindOwned.optional(:not_posted, 'AND status_id IS NULL')

  fragment :attached, '(status_id IS NOT NULL OR scheduled_status_id IS NOT NULL)'
  FindAttached = one 'SELECT * FROM media_attachments WHERE id = :id AND {attached} /*local*/'
  FindAttached.optional(:local, "AND remote_url = ''")
  FindLocalAttachedByShortcode = one <<~SQL
    SELECT * FROM media_attachments WHERE shortcode = :shortcode AND {attached} AND remote_url = ''
    ORDER BY id LIMIT 1
  SQL

  FindByIds = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM media_attachments WHERE id = ANY(:ids::bigint[]) ORDER BY id
  SQL
  ForScheduledStatus = many 'SELECT * FROM media_attachments WHERE scheduled_status_id = :id ORDER BY id'

  AccountFileBytes = value <<~SQL
    SELECT COALESCE(SUM(file_file_size), 0) FROM media_attachments WHERE account_id = :account_id
  SQL

  AccountBatch = many <<~SQL
    SELECT * FROM media_attachments WHERE account_id = :account_id /*after*/ ORDER BY id LIMIT :limit
  SQL
  AccountBatch.optional(:after, 'AND id > :after_id')

  fragment :orphaned, <<~SQL
    FROM media_attachments WHERE status_id IS NULL AND scheduled_status_id IS NULL AND created_at < :before
  SQL
  OrphanCount = value 'SELECT COUNT(*) {orphaned}'
  OrphanBatch = many 'SELECT * {orphaned} /*after*/ ORDER BY id LIMIT :limit'
  OrphanBatch.optional(:after, 'AND id > :after_id')

  fragment :cached_remote, <<~SQL
    FROM media_attachments m WHERE m.remote_url <> '' AND m.file_file_name IS NOT NULL AND m.created_at < :before
  SQL
  WITHOUT_LOCAL_INTERACTIONS = <<~SQL.squish.freeze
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
      .optional(:domain, source: <<~SQL.squish)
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

  Insert = one <<~SQL
    INSERT INTO media_attachments (
      /*id_column*/ account_id, status_id, scheduled_status_id, blurhash, description, file_content_type,
      file_file_name, file_file_size, file_meta, file_storage_schema_version, file_updated_at, processing,
      remote_url, shortcode, thumbnail_content_type, thumbnail_file_name, thumbnail_file_size, thumbnail_remote_url,
      thumbnail_storage_schema_version, thumbnail_updated_at, type, created_at, updated_at
    ) VALUES (
      /*id_value*/ :account_id, :status_id, :scheduled_status_id, :blurhash, :description, :file_content_type,
      :file_file_name, :file_file_size, :file_meta::json, :file_storage_schema_version, :file_updated_at, :processing,
      :remote_url, :shortcode, :thumbnail_content_type, :thumbnail_file_name, :thumbnail_file_size, :thumbnail_remote_url,
      :thumbnail_storage_schema_version, :thumbnail_updated_at, :type, :created_at, :updated_at
    ) RETURNING *
  SQL
  Insert.optional(:explicit_id, id_column: 'id,', id_value: ':id,')
  Insert.variant(:explicit_id)

  DeleteMany = exec 'DELETE FROM media_attachments WHERE id = ANY(:ids::bigint[])'
  ClearCachedFiles = exec <<~SQL
    UPDATE media_attachments SET file_file_name = NULL, file_content_type = NULL,
      file_file_size = NULL, file_updated_at = NULL, thumbnail_file_name = NULL,
      thumbnail_content_type = NULL, thumbnail_file_size = NULL, thumbnail_updated_at = NULL
    WHERE id = ANY(:ids::bigint[])
  SQL

  SetProcessingState = one <<~SQL
    UPDATE media_attachments SET processing = :processing, updated_at = :updated_at
    WHERE id = :id RETURNING processing, updated_at, status_id
  SQL

  CompleteProcessing = one <<~SQL
    UPDATE media_attachments SET processing = :processing, type = :type, updated_at = :updated_at,
      file_file_name = :file_file_name, file_content_type = :file_content_type, file_file_size = :file_file_size,
      file_updated_at = :file_updated_at, file_storage_schema_version = :file_storage_schema_version,
      file_meta = ((CASE WHEN json_typeof(file_meta) = 'object' THEN file_meta::jsonb ELSE '{}'::jsonb END)
        || :original_metadata::jsonb)::json
    WHERE id = :id RETURNING file_meta, processing, type, file_file_name, file_content_type, file_file_size,
      file_updated_at, file_storage_schema_version, updated_at, status_id
  SQL

  SetAccount = one 'UPDATE media_attachments SET account_id = :value WHERE id = :id RETURNING account_id'
  SetStatus = one 'UPDATE media_attachments SET status_id = :value WHERE id = :id RETURNING status_id'
  SetDescription = one 'UPDATE media_attachments SET description = :value WHERE id = :id RETURNING description'
  SetMetadata = one 'UPDATE media_attachments SET file_meta = :value::json WHERE id = :id RETURNING file_meta'
  SetProcessing = one 'UPDATE media_attachments SET processing = :value WHERE id = :id RETURNING processing'
  SetUpdatedAt = one 'UPDATE media_attachments SET updated_at = :value WHERE id = :id RETURNING updated_at'
end
