# frozen_string_literal: true

# Simulate an independent row change or invalid data without running posting
# callbacks. Normal edits in examples should use the real posting path.
module StatusFixture
  extend Qsql::Queries

  InsertTaggedObject = one <<~SQL
    INSERT INTO tagged_objects (status_id, ap_type, object_type, uri, object_id, created_at, updated_at)
    VALUES (:status_id, :ap_type, :object_type, :uri, :object_id, :now, :now) RETURNING id, status_id, created_at, updated_at
  SQL
  MovePoll = exec 'UPDATE polls SET status_id = :status_id, lock_version = lock_version + 1 WHERE id = :id'
  ChangeOptions = exec 'UPDATE polls SET options = :options::varchar[], lock_version = lock_version + 1 WHERE id = :id'
  DeleteConversation = exec 'DELETE FROM conversations WHERE id = :id'
  DeleteStat = exec 'DELETE FROM status_stats WHERE id = :id'

  def self.remove_counts(stat)
    Status.write { |db| DeleteStat.call(db, id: stat.id) } if stat
  end

  SetDeletedAt = exec 'UPDATE statuses SET deleted_at = :value WHERE id = :id'
  SetVisibility = exec 'UPDATE statuses SET visibility = :value WHERE id = :id'
  SetPollId = exec 'UPDATE statuses SET poll_id = :value WHERE id = :id'
  SetText = exec 'UPDATE statuses SET text = :value WHERE id = :id'
  SetOrderedMediaAttachmentIds = exec 'UPDATE statuses SET ordered_media_attachment_ids = :value::bigint[] WHERE id = :id'
  SetAccountId = exec 'UPDATE statuses SET account_id = :value WHERE id = :id'
  SetUri = exec 'UPDATE statuses SET uri = :value WHERE id = :id'
  SetQuoteApprovalPolicy = exec 'UPDATE statuses SET quote_approval_policy = :value WHERE id = :id'
  SetApplicationId = exec 'UPDATE statuses SET application_id = :value WHERE id = :id'
  SetLocal = exec 'UPDATE statuses SET local = :value WHERE id = :id'
  ROW_WRITERS = {
    local: SetLocal,
    deleted_at: SetDeletedAt, visibility: SetVisibility, poll_id: SetPollId,
    text: SetText, ordered_media_attachment_ids: SetOrderedMediaAttachmentIds, account_id: SetAccountId,
    uri: SetUri, quote_approval_policy: SetQuoteApprovalPolicy, application_id: SetApplicationId,
  }.freeze

  # The production content writer cannot change identity, visibility or
  # deletion state. Use fixture-only SQL for those independent mutations.
  def self.write_row(status, **fields)
    fields[:visibility] = Status::VISIBILITIES.index(fields[:visibility].to_s) if fields.key?(:visibility)
    Status.write do |db|
      fields.each { |key, value| ROW_WRITERS.fetch(key).call(db, id: status.id, value:) }
    end
    status.reload
    true
  end

  def self.counts(stat, **values)
    stat.assign_attributes(values)
    raise Mastodon::Persistence::RecordInvalid, stat unless stat.store_counts

    stat
  end

  # Bypass validation to represent stale, untrusted or corrupt counts.
  def self.raw_counts(stat, **values)
    stat.assign_attributes(values)
    raise Mastodon::Persistence::RecordNotFound unless stat.write_counts(values.keys)

    stat.mark_persisted
  end
end
