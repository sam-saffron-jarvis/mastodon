# frozen_string_literal: true

module Posting::History
  def self.exists?(status)
    status.persisted? && Status.read { |db| Posting::Queries::HasEditHistory.call(db, status_id: status.id) }
  end

  def self.capture_baseline(status)
    capture(status, at_time: status.created_at) unless exists?(status)
  end

  def self.capture(status, account_id: nil, at_time: nil)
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
      quote_id: status.quote&.id
    ).preload_status(status)
  end

  def self.record!(status, account_id: nil, at_time: nil, rate_limit: true)
    append!(capture(status, account_id:, at_time:), rate_limit:)
  end

  def self.record_in!(db, transaction, status, account_id: nil, at_time: nil, rate_limit: true)
    append_in!(db, transaction, capture(status, account_id:, at_time:), rate_limit:)
  end

  # Appends one revision row from an already captured value. The snapshot is
  # left untouched; the inserted row is returned as a persisted StatusEdit.
  def self.append!(edit, rate_limit: false)
    Status.write { |db, transaction| append_in!(db, transaction, edit, rate_limit:) }
  end

  # The edit operation already owns a transaction. Joining it avoids a nested
  # savepoint and refunds the rate reservation when that transaction rolls back.
  def self.append_in!(db, transaction, edit, rate_limit: false)
    raise Mastodon::Persistence::RecordInvalid, edit unless edit.valid?

    now = Time.now.utc
    created_at = (edit.created_at || now).getutc.floor(6)
    updated_at = now.getutc.floor(6)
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
      created_at: created_at,
      updated_at: updated_at
    )
    Posting::RateLimit.charge(edit.account, transaction) if rate_limit
    StatusEdit.from_row(row.to_h).preload_status(edit.status)
  end
end
