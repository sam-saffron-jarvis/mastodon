# frozen_string_literal: true

# Ordinary saves and quote creation share draft persistence, but have
# different commit/rollback contracts. Quotes::Creation owns its own phases.
module Posting::Insert
  def self.call(status, validate: true, rate_limit: false, after_commit: nil)
    status.prepare_draft!(validate:)

    Status.write do |db, transaction|
      status.insert_draft!(db, transaction:)
      Posting::RateLimit.charge(status.account, transaction) if rate_limit
      transaction.after_commit { Posting::Created.call(status) }
      transaction.after_commit { after_commit.call } if after_commit
    end
    true
  end
end
