# frozen_string_literal: true

module Quotes::Creation
  def self.save_pending!(status, target)
    quote = Quotes::Draft.attach(status, target)
    persist_pending!(status, quote)
    quote
  end

  def self.persist_pending!(status, quote)
    raise ArgumentError, 'expected a new status with a pending quote' unless status.new_record? && quote&.new_record? && quote.pending?

    status.prepare_draft_for_insert!
    draft_id, root_id = status.id, status.conversation_id
    limiter = RateLimiter.new(status.account, family: :statuses) if status.rate_limit? && status.account.local?

    Status.write do |db, transaction|
      recorded = false
      transaction.after_rollback do
        # A broken connection is not evidence that PostgreSQL rolled back.
        next if db.pg.finished? || db.pg.status == PG::CONNECTION_BAD

        status.restore_quote_draft!(quote, id: draft_id, conversation_id: root_id)
        limiter.rollback! if recorded
      end

      # Save the quote last: it validates against the already persisted
      # status, linked conversation root and charged rate reservation.
      status.insert_draft!(db, defer_quote: true)
      Posting::LinkConversationRoot.call(status) if status.conversation && status.in_reply_to_id.nil?
      if limiter
        limiter.record!
        recorded = true
      end
      status.persist_pending_quote!(quote)
      transaction.after_commit { Posting::Created.call(status, pending_quote: true) }
    end
    status
  end

  def self.finish!(status, quote)
    quote.ensure_quoted_access

    # A relationship change after creation authorization can prevent local
    # acceptance, but does not undo the pending quote or suppress the post.
    target = quote.quoted_status
    quote.accept! if target.local? && StatusPolicy.new(status.account, target).quote?

    Antispam.new(status).local_preflight_check!
    save_final!(status)
  end

  def self.save_final!(status)
    Status.write do
      # Sample the owned poll during the final save, before distribution. A
      # missing poll is also a snapshot: dispatch and rendering use this object.
      status.poll
      validate_and_finalize!(status)
    end
  end

  def self.validate_and_finalize!(status)
    raise ArgumentError, 'expected a saved status' unless status.persisted?
    raise Mastodon::Persistence::RecordInvalid, status unless status.valid?

    if status.changed?
      status.save!(validate: false)
    else
      Status.write { |_, transaction| transaction.after_commit { Posting::Updated.call(status) } }
    end
    status
  end
end
