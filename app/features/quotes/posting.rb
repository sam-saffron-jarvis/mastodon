# frozen_string_literal: true

# The posting status commits before access and acceptance. The final save is
# a validation boundary, not permission to overwrite a concurrent edit.
module Quotes::Posting
  def quote
    return @quote if defined?(@quote) && !@quote&.destroyed?
    return unless persisted?

    @quote = Quote.find_by(status_id: id)
    @quote&.preload_status(self)
  end

  def preload_quote(record)
    @quote = record
    self
  end

  def quote=(record)
    assign_pending_quote(record)
  end

  def assign_pending_quote(record)
    @pending_quote = record
    @quote = record
    self
  end

  def save_pending_quote!
    pending = @pending_quote
    raise ArgumentError, 'expected a new status with a pending quote' unless new_record? && pending&.new_record? && pending.pending?

    prepare_timestamps
    raise Mastodon::Persistence::RecordInvalid, self unless valid?

    draft_id, root_id = id, conversation_id
    limiter = RateLimiter.new(account, family: :statuses) if rate_limit? && account.local?
    self.class.write do |db, transaction|
      recorded = false
      transaction.after_rollback do
        # No acknowledgement is not evidence that PostgreSQL rolled back.
        next if db.pg.finished? || db.pg.status == PG::CONNECTION_BAD

        restore_pending_quote(pending, draft_id, root_id)
        limiter.rollback! if recorded
      end

      # Unlike a normal status save, the quote is the final insert. Its
      # validation sees a persisted status, linked root and rate reservation.
      @pending_quote = nil
      insert_record(db)
      update_conversation if conversation && in_reply_to_id.nil?
      if limiter
        limiter.record!
        recorded = true
      end
      persist_quote!(pending)
      transaction.after_commit { pending_quote_committed }
    end
    self
  end

  def finalize_quote!
    raise ArgumentError, 'expected a saved status' unless persisted?
    raise Mastodon::Persistence::RecordInvalid, self unless valid?

    if changed?
      save!(validate: false)
    else
      self.class.write { |_, transaction| transaction.after_commit { Posting::Updated.call(self) } }
    end
    self
  end

  private

  def persist_quote!(pending)
    pending.status = self
    pending.account ||= account
    pending.quoted_account ||= pending.quoted_status&.account
    pending.save!
    @quote = pending
    @pending_quote = nil
  end

  def restore_pending_quote(pending, draft_id, root_id)
    self.id = draft_id
    self.conversation_id = root_id
    @conversation = @built_conversation = nil unless root_id
    @saved_snapshot = nil
    mark_new_record
    pending.id = nil
    pending.status = self
    pending.mark_new_record
    assign_pending_quote(pending)
  end

  def pending_quote_committed
    reset_active_mentions
    trigger_create_webhooks if local?
    unless direct_visibility?
      account.increment_count!(:statuses_count, status_created_at: created_at)
      thread&.increment_count!(:replies_count) if in_reply_to_id && distributable?
    end
    store_uri if local?
    update_statistics if local?
    announce_new_content_to_subscribed_fasp
    announce_trends_to_subscribed_fasp
  end
end
