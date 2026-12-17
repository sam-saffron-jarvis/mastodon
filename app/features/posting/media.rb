# frozen_string_literal: true

module Posting::Media
  module_function

  def load(account, raw_ids)
    return [] if raw_ids.blank? || !raw_ids.is_a?(Enumerable)

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.too_many') if raw_ids.size > Status::MEDIA_ATTACHMENTS_LIMIT

    ids = raw_ids.map(&:to_i)
    rows = Status.read { |db| StatusGraphQueries::UnattachedMediaForAccount.call(db, account_id: account.id, ids:) }
    attachments = rows.map { |row| MediaAttachment.instantiate(row.to_h).preload_account(account) }
    validate!(ids, attachments)
    attachments
  end

  def with_claimed(account, attachments)
    return yield attachments unless attachments.any?(&:persisted?)

    # Keep the row locks through status save, or through the pending quote
    # save. The quote's separate acceptance phase does not hold upload locks.
    Status.write do |db|
      yield claimed(db, account.id, attachments, account:)
    end
  end

  def claimed(db, account_id, attachments, account: nil)
    ids = attachments.select(&:persisted?).map(&:id).uniq
    return attachments if ids.empty?

    rows = StatusGraphQueries::UnattachedMediaForAccount.variant(:lock).call(db, account_id:, ids:)
    by_id = rows.to_h do |row|
      upload = MediaAttachment.instantiate(row.to_h)
      upload.preload_account(account) if account
      [row.id, upload]
    end
    validate_ids!(ids, by_id.keys)
    current = attachments.map { |upload| by_id.fetch(upload.id, upload) }
    validate_content!(current)
    current
  end

  # After inserting the post row, link only the attachments that the caller
  # actually loaded or assigned. A missing cache is not a second media read.
  def persist_for_status(db, status, attachment_ids:, attachments:, transaction: nil)
    if attachment_ids.present?
      ids = Array(attachment_ids).map(&:to_i).uniq
      StatusGraphQueries::AttachMediaAttachmentsByIds.call(db, ids:, status_id: status.id, updated_at: Time.now.utc.floor(6)) unless ids.empty?
    end

    Array(attachments).each do |media|
      next if media.nil? || media.destroyed?

      if media.new_record?
        media.status = status
        media.account ||= status.account
        media.save!(db:, transaction:)
      elsif media.status_id != status.id
        StatusGraphQueries::AttachMediaAttachment.variant(:timestamp).call(
          db, id: media.id, status_id: status.id, updated_at: Time.now.utc.floor(6)
        )
        media.status_id = status.id
        media.preload_status(status) if media.respond_to?(:preload_status)
      end
    end
  end

  def validate!(ids, attachments)
    validate_ids!(ids, attachments.map(&:id))
    validate_content!(attachments)
  end
  private_class_method :validate!

  def validate_ids!(ids, found_ids)
    missing = ids - found_ids
    return if missing.empty?

    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_found', ids: missing.join(', '))
  end
  private_class_method :validate_ids!

  def validate_content!(attachments)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.images_and_video') if attachments.size > 1 && attachments.any?(&:audio_or_video?)
    raise Mastodon::ValidationError, I18n.t('media_attachments.validations.not_ready') if attachments.any?(&:not_processed?)
  end
  private_class_method :validate_content!
end
