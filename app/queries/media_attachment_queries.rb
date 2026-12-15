# frozen_string_literal: true

module MediaAttachmentQueries
  extend Qsql::Queries

  SetAccount = one 'UPDATE media_attachments SET account_id = :value WHERE id = :id RETURNING account_id'
  SetStatus = one 'UPDATE media_attachments SET status_id = :value WHERE id = :id RETURNING status_id'
  SetDescription = one 'UPDATE media_attachments SET description = :value WHERE id = :id RETURNING description'
  SetMetadata = one 'UPDATE media_attachments SET file_meta = :value::json WHERE id = :id RETURNING file_meta'
  SetProcessing = one 'UPDATE media_attachments SET processing = :value WHERE id = :id RETURNING processing'
  SetUpdatedAt = one 'UPDATE media_attachments SET updated_at = :value WHERE id = :id RETURNING updated_at'
end
