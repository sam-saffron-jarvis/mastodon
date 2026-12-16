# frozen_string_literal: true

# Ordinary saves and quote creation share draft persistence, but have
# different commit/rollback contracts. Quotes::Creation owns its own phases.
module Posting::Save
  def self.call(status, validate: true)
    return false unless status.prepare_for_save(validate:)

    Status.write do |db, transaction|
      if status.new_record?
        status.insert_draft!(db)
        Posting::LinkConversationRoot.call(status) if status.conversation && status.in_reply_to_id.nil?
        charge(status, transaction) if status.rate_limit? && status.account&.local?
        transaction.after_commit { Posting::Created.call(status) }
      else
        status.persist_changes!(db)
        transaction.after_commit { Posting::Updated.call(status) }
      end
    end
    true
  end

  # The reservation belongs to the insert, not to the mutable post. A later
  # edit can roll back to a savepoint while the original post still commits.
  def self.charge(status, transaction)
    limiter = RateLimiter.new(status.account, family: :statuses)
    limiter.record!
    transaction.after_rollback do
      limiter.rollback!
    rescue StandardError
      # A Redis outage must not mask the database error that caused rollback.
      nil
    end
  end
  private_class_method :charge
end
