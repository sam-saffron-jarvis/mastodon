# frozen_string_literal: true

# The stored row and its typed binds, independent of attachment flushing and
# the transaction chosen by its caller.
module MediaPersistence
  def self.save(db, media, new_record:)
    binds = {
      account_id: media.account_id, status_id: media.status_id, scheduled_status_id: media.scheduled_status_id,
      blurhash: media.blurhash, description: media.description, file_content_type: media.file_content_type,
      file_file_name: media.file_file_name, file_file_size: media.file_file_size,
      file_meta: media.file_meta, file_storage_schema_version: media.file_storage_schema_version,
      file_updated_at: media.file_updated_at&.getutc&.floor(6), processing: media.processing_value,
      remote_url: media.remote_url || '', shortcode: media.shortcode, thumbnail_content_type: media.thumbnail_content_type,
      thumbnail_file_name: media.thumbnail_file_name, thumbnail_file_size: media.thumbnail_file_size,
      thumbnail_remote_url: media.thumbnail_remote_url, thumbnail_storage_schema_version: media.thumbnail_storage_schema_version,
      thumbnail_updated_at: media.thumbnail_updated_at&.getutc&.floor(6), type: media.type_value,
      updated_at: media.updated_at&.getutc&.floor(6),
    }
    return MediaAttachmentQueries::Update.call(db, id: media.id, **binds) unless new_record

    binds[:created_at] = media.created_at&.getutc&.floor(6)
    if media.id
      MediaAttachmentQueries::Insert.variant(:explicit_id).call(db, id: media.id, **binds)
    else
      MediaAttachmentQueries::Insert.call(db, **binds)
    end
  end
end
