# frozen_string_literal: true

module Posting::EditMedia
  def self.call(db, transaction, status, ids:, attributes:)
    previous_ids = status.ordered_media_attachments.map(&:id)
    attachments = lock_selection(db, status, ids)
    attachment_ids = attachments.map(&:id)
    additions = attachment_ids - previous_ids
    significantly_changed = false

    (attributes || []).each do |entry|
      media = attachments.find { |attachment| attachment.id == entry[:id].to_i }
      next if media.nil?

      media.assign_attributes(entry.slice(:thumbnail, :description, :focus))
      media.save!(db:, transaction:)
      significantly_changed ||= media.significantly_changed?
    end

    StatusGraphQueries::AttachMediaAttachmentsByIds.call(db, ids: additions, status_id: status.id, updated_at: Time.now.utc.floor(6)) if additions.any?
    status.ordered_media_attachment_ids = (ids || []).map(&:to_i) & attachment_ids
    status.preload_media_attachments(attachments)
    attachments.each do |media|
      media.status_id = status.id
      media.preload_status(status) if media.respond_to?(:preload_status)
    end
    significantly_changed || previous_ids != status.ordered_media_attachment_ids
  end

  def self.lock_selection(db, status, ids)
    return [] if ids.blank? || !ids.is_a?(Enumerable)

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.too_many') if ids.size > Status::MEDIA_ATTACHMENTS_LIMIT

    rows = StatusGraphQueries::AccountMediaForUpdate.variant(:lock).call(
      db, account_id: status.account_id, status_id: status.id, ids: ids.take(Status::MEDIA_ATTACHMENTS_LIMIT).map(&:to_i)
    )
    attachments = rows.map { |row| MediaAttachment.instantiate(row.to_h).preload_account(status.account) }
    missing = ids.map(&:to_i) - attachments.map(&:id)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_found', ids: missing.join(', ')) if missing.any?
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.images_and_video') if attachments.size > 1 && attachments.any?(&:audio_or_video?)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_ready') if attachments.any?(&:not_processed?)

    attachments
  end
  private_class_method :lock_selection
end
