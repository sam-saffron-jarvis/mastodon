# frozen_string_literal: true

# Ordinary saves and quote creation share draft persistence, but have
# different commit/rollback contracts. Quotes::Creation owns its own phases.
class Posting::Save
  def call(status, validate: true)
    return false unless status.prepare_for_save(validate:)

    if status.new_record?
      insert!(status)
    else
      update!(status)
    end
    true
  rescue Mastodon::Persistence::RecordInvalid, Mastodon::Persistence::RecordNotUnique
    rollback_rate_limit(status)
    raise
  rescue PG::Error => e
    rollback_rate_limit(status)
    Mastodon::Persistence.raise_pg_error(e)
  end

  private

  def insert!(status)
    Status.write do |db, transaction|
      status.insert_draft!(db)
      Posting::LinkConversationRoot.call(status) if status.conversation && status.in_reply_to_id.nil?
      record_rate_limit(status) if status.rate_limit? && status.account&.local?

      if transaction.respond_to?(:after_commit)
        transaction.after_commit do
          @rate_limit_recorded = false
          Posting::Created.call(status)
        end
        transaction.after_rollback { rollback_rate_limit(status) } if transaction.respond_to?(:after_rollback)
      else
        Posting::Created.call(status)
      end
    end
  end

  def update!(status)
    Status.write do |db, transaction|
      status.persist_changes!(db)
      if transaction.respond_to?(:after_commit)
        transaction.after_commit { Posting::Updated.call(status) }
      else
        Posting::Updated.call(status)
      end
    end
  end

  def record_rate_limit(status)
    RateLimiter.new(status.account, family: :statuses).record!
    @rate_limit_recorded = true
  end

  def rollback_rate_limit(status)
    return unless @rate_limit_recorded

    RateLimiter.new(status.account, family: :statuses).rollback!
    @rate_limit_recorded = false
  rescue StandardError
    nil
  end
end
