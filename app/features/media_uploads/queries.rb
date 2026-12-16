# frozen_string_literal: true

module MediaUploads
  module Queries
    extend Qsql::Queries

    # An upload may finish transcoding or be claimed by a post while its
    # thumbnail is being processed. Recheck ownership and merge only our keys.
    Edit = one <<~SQL
      UPDATE media_attachments SET
        description = CASE WHEN :set_description THEN :description ELSE description END,
        file_meta = CASE WHEN :metadata::jsonb IS NULL THEN file_meta ELSE
          ((CASE WHEN json_typeof(file_meta) = 'object' THEN file_meta::jsonb ELSE '{}'::jsonb END)
            || :metadata::jsonb)::json END,
        blurhash = CASE WHEN :set_thumbnail THEN :blurhash ELSE blurhash END,
        thumbnail_file_name = CASE WHEN :set_thumbnail THEN :thumbnail_file_name ELSE thumbnail_file_name END,
        thumbnail_content_type = CASE WHEN :set_thumbnail THEN :thumbnail_content_type ELSE thumbnail_content_type END,
        thumbnail_file_size = CASE WHEN :set_thumbnail THEN :thumbnail_file_size ELSE thumbnail_file_size END,
        thumbnail_storage_schema_version = CASE WHEN :set_thumbnail THEN :thumbnail_storage_schema_version ELSE thumbnail_storage_schema_version END,
        thumbnail_updated_at = CASE WHEN :set_thumbnail THEN :thumbnail_updated_at ELSE thumbnail_updated_at END,
        updated_at = :updated_at
      WHERE id = :id AND account_id = :account_id AND status_id IS NULL
      RETURNING *
    SQL

    RemoveUnposted = one <<~SQL
      DELETE FROM media_attachments
      WHERE id = :id AND account_id = :account_id AND status_id IS NULL
      RETURNING *
    SQL

    Posted = value <<~SQL
      SELECT status_id FROM media_attachments
      WHERE id = :id AND account_id = :account_id AND status_id IS NOT NULL
    SQL
  end
end
