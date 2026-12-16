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

  Update = one <<~SQL
    UPDATE media_attachments SET account_id = :account_id, status_id = :status_id,
      scheduled_status_id = :scheduled_status_id, blurhash = :blurhash, description = :description,
      file_content_type = :file_content_type, file_file_name = :file_file_name,
      file_file_size = :file_file_size, file_meta = :file_meta::json,
      file_storage_schema_version = :file_storage_schema_version, file_updated_at = :file_updated_at,
      processing = :processing, remote_url = :remote_url, shortcode = :shortcode,
      thumbnail_content_type = :thumbnail_content_type, thumbnail_file_name = :thumbnail_file_name,
      thumbnail_file_size = :thumbnail_file_size, thumbnail_remote_url = :thumbnail_remote_url,
      thumbnail_storage_schema_version = :thumbnail_storage_schema_version,
      thumbnail_updated_at = :thumbnail_updated_at, type = :type, updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  Delete = exec 'DELETE FROM media_attachments WHERE id = :id'

  SetAccount = one 'UPDATE media_attachments SET account_id = :value WHERE id = :id RETURNING account_id'
  SetStatus = one 'UPDATE media_attachments SET status_id = :value WHERE id = :id RETURNING status_id'
  SetDescription = one 'UPDATE media_attachments SET description = :value WHERE id = :id RETURNING description'
  SetMetadata = one 'UPDATE media_attachments SET file_meta = :value::json WHERE id = :id RETURNING file_meta'
  SetProcessing = one 'UPDATE media_attachments SET processing = :value WHERE id = :id RETURNING processing'
  SetUpdatedAt = one 'UPDATE media_attachments SET updated_at = :value WHERE id = :id RETURNING updated_at'
end
