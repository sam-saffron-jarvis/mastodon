# frozen_string_literal: true

module MediaProcessing::Queries
  extend Qsql::Queries

  SetProcessingState = one <<~SQL
    UPDATE media_attachments SET processing = :processing, updated_at = :updated_at
    WHERE id = :id RETURNING processing, updated_at, status_id
  SQL

  fragment :processed_original, <<~SQL
    type = :type, updated_at = :updated_at,
      file_file_name = :file_file_name, file_content_type = :file_content_type, file_file_size = :file_file_size,
      file_updated_at = :file_updated_at, file_storage_schema_version = :file_storage_schema_version,
      file_meta = ((CASE WHEN json_typeof(file_meta) = 'object' THEN file_meta::jsonb ELSE '{}'::jsonb END)
        || :original_metadata::jsonb)::json
  SQL

  SaveOriginal = one <<~SQL
    UPDATE media_attachments SET {processed_original}, blurhash = :blurhash
    WHERE id = :id RETURNING *
  SQL

  CompleteProcessing = one <<~SQL
    UPDATE media_attachments SET {processed_original}, processing = :processing
    WHERE id = :id RETURNING status_id
  SQL
end
