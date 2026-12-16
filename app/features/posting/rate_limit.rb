# frozen_string_literal: true

module Posting::RateLimit
  # The reservation belongs to the write, not to the mutable post. A later
  # edit can roll back to a savepoint while the original post still commits.
  def self.charge(account, transaction)
    return unless account&.local?

    limiter = RateLimiter.new(account, family: :statuses)
    limiter.record!
    transaction.after_rollback do
      limiter.rollback!
    rescue StandardError
      # A Redis outage must not mask the database error that caused rollback.
      nil
    end
  end
end
