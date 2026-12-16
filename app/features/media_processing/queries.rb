# frozen_string_literal: true

module MediaProcessing
  module Queries
    extend Qsql::Queries

    SetProcessingState = one <<~SQL
      UPDATE media_attachments SET processing = :processing, updated_at = :updated_at
      WHERE id = :id RETURNING processing, updated_at, status_id
    SQL

    # Paperclip saves the original before the worker marks it complete. Both
    # writes own exactly the same fields; the thumbnail owns the blurhash.
    SaveOriginal = one <<~SQL
      UPDATE media_attachments SET
        processing = COALESCE(:processing, processing), type = :type, updated_at = :updated_at,
        file_file_name = :file_file_name, file_content_type = :file_content_type, file_file_size = :file_file_size,
        file_updated_at = :file_updated_at, file_storage_schema_version = :file_storage_schema_version,
        file_meta = ((CASE WHEN json_typeof(file_meta) = 'object' THEN file_meta::jsonb ELSE '{}'::jsonb END)
          || :original_metadata::jsonb)::json
      WHERE id = :id RETURNING *
    SQL
  end
end
