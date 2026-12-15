# frozen_string_literal: true

module Quotes::Access
  def self.grant(quote)
    return unless quote.persisted?

    status = quote.status
    account = quote.quoted_account
    return unless status && account

    # Keep an existing mention (including a non-silent one) untouched. The
    # unique index also protects this pair if a mention arrives after the read.
    Mention.write do |db, transaction|
      pair = { account_id: account.id, status_id: status.id }
      next if StatusGraphQueries::MentionExists.call(db, **pair, exclude_id: 0)

      now = Time.current.getutc.floor(6)
      row = StatusGraphQueries::InsertMention.call(db, **pair, silent: true, created_at: now, updated_at: now)
      status.reset_mentions
      transaction.after_rollback { status.reset_mentions }
      Mention.instantiate(row.to_h).preload_status(status).preload_account(account)
    end
  rescue Mastodon::Persistence::RecordNotUnique
    nil
  end
end
