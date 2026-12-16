# frozen_string_literal: true

# Unlike bulk maintenance, destroying one attachment unlinks its storage and
# invalidates its existing paths only after the row deletion commits.
module MediaMaintenance::Remove
  def self.call(media)
    return media.mark_destroyed unless media.persisted?

    MediaAttachment.write do |db, transaction|
      after_commit(transaction, media) if MediaAttachmentQueries::Delete.call(db, id: media.id).positive?
    end
    media.mark_destroyed
  end

  def self.after_commit(transaction, media)
    paths = paths_to_invalidate(media) if Rails.configuration.x.cache_buster.enabled
    transaction.after_commit do
      remove_file(media, :file)
      remove_file(media, :thumbnail)
      CacheBusterWorker.push_bulk(paths) { |path| [path] } if paths.present?
    end
  end

  def self.paths_to_invalidate(media)
    MediaAttachment.attachment_definitions.keys.flat_map do |name|
      attachment = media.public_send(name)
      next [] if attachment.blank?

      (MediaAttachment::DEFAULT_STYLES | attachment.styles.keys).filter_map { |style| attachment.url(style) }
    end
  end
  private_class_method :paths_to_invalidate

  def self.remove_file(media, name)
    attachment = media.public_send(name)
    attachment.destroy if media.public_send(:"#{name}_file_name").present? || attachment.queued_for_write.any?
  rescue StandardError => e
    # Preserve best-effort cleanup of the other attachment after a failure.
    Rails.logger.warn("media #{name} cleanup failed: #{e.class}: #{e.message}")
  end
  private_class_method :remove_file
end
