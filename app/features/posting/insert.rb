# frozen_string_literal: true

# Ordinary saves and quote creation share draft persistence, but have
# different commit/rollback contracts. Quotes::Creation owns its own phases.
module Posting::Insert
  def self.call(status, validate: true, rate_limit: false)
    status.prepare_draft!(validate:)

    Status.write do |db, transaction|
      status.insert_draft!(db)
      Posting::RateLimit.charge(status.account, transaction) if rate_limit
      transaction.after_commit { Posting::Created.call(status) }
    end
    true
  end
end
