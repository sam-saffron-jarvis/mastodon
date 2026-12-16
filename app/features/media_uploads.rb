# frozen_string_literal: true

module MediaUploads
  def self.edit!(upload, attributes)
    edits = attributes.to_h.symbolize_keys.slice(:description, :focus, :thumbnail)
    upload.assign_attributes(edits)
    raise Mastodon::Persistence::RecordInvalid, upload unless upload.valid?

    MediaAttachment.write do |db|
      row = Queries::Edit.call(
        db, id: upload.id, account_id: upload.account_id, updated_at: Time.now.utc.floor(6),
        set_description: edits.key?(:description), description: upload.description,
        metadata: metadata(upload, edits), set_thumbnail: edits.key?(:thumbnail), blurhash: upload.blurhash,
        thumbnail_file_name: upload.thumbnail_file_name, thumbnail_content_type: upload.thumbnail_content_type,
        thumbnail_file_size: upload.thumbnail_file_size, thumbnail_storage_schema_version: upload.thumbnail_storage_schema_version,
        thumbnail_updated_at: upload.thumbnail_updated_at&.getutc&.floor(6)
      )
      raise Mastodon::Persistence::RecordNotFound unless row

      upload.flush_attachments
      MediaAttachment.instantiate(row.to_h)
    end
  end

  # Delete first. Only a failed delete needs to distinguish an upload that
  # is now part of a post (422) from one the caller cannot see (404).
  def self.remove_unposted!(account_id, raw_id)
    id = MediaAttachment.cast_id(raw_id)
    raise Mastodon::Persistence::RecordNotFound unless id

    MediaAttachment.write do |db, transaction|
      row = Queries::RemoveUnposted.call(db, id:, account_id:)
      unless row
        next false if Queries::Posted.call(db, id:, account_id:)

        raise Mastodon::Persistence::RecordNotFound
      end

      MediaMaintenance::Remove.after_commit(transaction, MediaAttachment.instantiate(row.to_h))
      true
    end
  end

  def self.metadata(upload, edits)
    keys = []
    keys << :focus if edits[:focus].present?
    keys.push(:small, :colors) if edits[:thumbnail].present?
    upload.file_meta&.with_indifferent_access&.slice(*keys).presence if keys.any?
  end
  private_class_method :metadata
end
