# frozen_string_literal: true

# The slow transcode runs between short writes. Completion merges only the
# processed original, leaving concurrent owner edits and post linkage intact.
module MediaProcessing
  module_function

  def transcode!(media)
    row = write(Queries::SetProcessingState, media.id, processing: state(:in_progress))
    media.reprocess_original!(row)
    raise Mastodon::Persistence::RecordInvalid, media unless media.valid?

    write(Queries::CompleteProcessing, media.id, processing: state(:complete), **original_binds(media)) { media.flush_attachments }
    true
  end

  # Paperclip invokes instance.save during reprocess!, before completion.
  # Its copy predates the transcode and must not restore caption, thumbnail,
  # focus or post linkage from the start of the job.
  def save_original(db, media)
    Queries::SaveOriginal.call(db, id: media.id, updated_at: media.updated_at.getutc.floor(6), blurhash: media.blurhash, **original_binds(media))
  end

  def original_binds(media)
    original = media.file_meta.is_a?(Hash) ? media.file_meta.with_indifferent_access.slice(:original) : {}
    { type: media.type_value, file_file_name: media.file_file_name, file_content_type: media.file_content_type,
      file_file_size: media.file_file_size, file_updated_at: media.file_updated_at&.getutc&.floor(6),
      file_storage_schema_version: media.file_storage_schema_version, original_metadata: original }
  end
  private_class_method :original_binds

  def fail!(raw_id)
    id = MediaAttachment.cast_id(raw_id)
    raise Mastodon::Persistence::RecordNotFound if id.nil?

    write(Queries::SetProcessingState, id, processing: state(:failed))
    true
  end

  def state(value)
    MediaAttachment::PROCESSING_STATES.index(value.to_s)
  end
  private_class_method :state

  def write(query, id, **binds)
    MediaAttachment.write do |db, transaction|
      row = query.call(db, id:, updated_at: Time.now.utc.floor(6), **binds)
      raise Mastodon::Persistence::RecordNotFound unless row

      yield if block_given?
      if row.status_id
        key = "v3:statuses/#{row.status_id}"
        transaction.after_commit { Rails.cache.delete(key) }
      end
      row
    end
  end
  private_class_method :write
end
