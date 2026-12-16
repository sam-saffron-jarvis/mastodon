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
    append!(capture(status, **options))
  end

  def self.append!(edit)
    now = Time.now.utc
    edit.created_at ||= now
    edit.updated_at = now
    Status.write do |db, transaction|
      row = StatusGraphQueries::InsertStatusEdit.call(
        db,
        media_descriptions: edit.media_descriptions,
        ordered_media_attachment_ids: edit.ordered_media_attachment_ids,
        poll_options: edit.poll_options,
        sensitive: edit.sensitive,
        spoiler_text: edit.spoiler_text || '',
        text: edit.text || '',
        account_id: edit.account_id,
        quote_id: edit.quote_id,
        status_id: edit.status_id,
        created_at: edit.created_at.getutc.floor(6),
        updated_at: edit.updated_at.getutc.floor(6)
      )
      edit.assign_attributes(row.to_h)

      if edit.rate_limit? && (account = edit.account)&.local?
        limiter = RateLimiter.new(account, family: :statuses)
        limiter.record!
        transaction.after_rollback { limiter.rollback! }
      end
      true
    end
  end
end
