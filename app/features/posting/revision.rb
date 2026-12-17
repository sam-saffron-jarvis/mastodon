# frozen_string_literal: true

# Editing content must never re-save a cached graph. Media, tags, mentions,
# polls and quotes are reconciled by their respective editing operations.
module Posting::Revision
  CONTENT = %w(text spoiler_text sensitive edited_at language ordered_media_attachment_ids poll_id quote_approval_policy updated_at).freeze
  private_constant :CONTENT

  def self.commit!(status, validate: true)
    raise Mastodon::Persistence::RecordInvalid, status unless call(status, validate:)

    status
  end

  def self.call(status, validate: true)
    Status.write { |db, transaction| call_in(db, transaction, status, validate:) }
  end

  # Callers that already hold the write transaction use it directly instead of
  # opening a nested savepoint around the revision update.
  def self.commit_in!(db, transaction, status, validate: true)
    raise Mastodon::Persistence::RecordInvalid, status unless call_in(db, transaction, status, validate:)

    status
  end

  def self.call_in(db, transaction, status, validate: true)
    raise ArgumentError, 'expected a persisted post' unless status.persisted?
    return false if validate && !status.valid?

    edits = status.changes.transform_values(&:last)
    unsupported = edits.keys - CONTENT
    raise ArgumentError, "Not a content revision: #{unsupported.join(', ')}" unless unsupported.empty?

    row = Posting::Queries::ReviseContent.call(
      db, id: status.id, author: status.account_id, now: Time.now.utc.floor(6),
      text: edits['text'], spoiler_text: edits['spoiler_text'], sensitive: edits['sensitive'],
      change_edit_time: edits.key?('edited_at'), edited_at: edits['edited_at'], quote_policy: edits['quote_approval_policy'],
      change_language: edits.key?('language'), language: edits['language'],
      reorder: edits.key?('ordered_media_attachment_ids'), media_ids: edits['ordered_media_attachment_ids'],
      change_poll: edits.key?('poll_id'), poll_id: edits['poll_id']
    )
    status.accept_revision!(row)
    transaction.after_commit { Posting::Updated.call(status) }
    true
  end
  private_class_method :call_in
end
