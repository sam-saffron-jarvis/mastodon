# frozen_string_literal: true

module Posting::History
  def self.exists?(status)
    status.persisted? && Status.read { |db| Posting::Queries::HasEditHistory.call(db, status_id: status.id) }
  end

  def self.capture_baseline(status)
    capture(status, at_time: status.created_at, rate_limit: false) unless exists?(status)
  end

  def self.capture(status, account_id: nil, at_time: nil, rate_limit: true)
    attachments = status.ordered_media_attachments
    StatusEdit.new(
      status_id: status.id,
      text: status.text,
      spoiler_text: status.spoiler_text,
      sensitive: status.sensitive,
      ordered_media_attachment_ids: attachments.map(&:id),
      media_descriptions: attachments.map(&:description),
      poll_options: status.preloadable_poll&.options&.dup,
      account_id: account_id || status.account_id,
      created_at: at_time || status.edited_at,
      quote_id: status.quote&.id,
      rate_limit: rate_limit
    )
  end

  def self.record!(status, **options)
    capture(status, **options).save!
  end
end
