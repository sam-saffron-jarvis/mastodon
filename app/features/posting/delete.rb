# frozen_string_literal: true

module Posting::Delete
  def self.call(status, redraft:)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      # Only the transaction that first discards the kept row may enqueue its
      # removal. The worker owns physical deletion, counts, and federation.
      raise Mastodon::Persistence::RecordNotFound unless Posting::Discard.call(status)

      # Rendering the redraft builds an empty stat in stock, which the
      # discard saves. Never replace counts committed in the meantime.
      StatusGraphQueries::EnsureDiscardedStatusStat.call(db, status_id: status.id, now: status.deleted_at)
      StatusPins.unpin(account_id: status.account_id, status_id: status.id)
      status.account.statuses_count -= 1
      transaction.after_commit { RemovalWorker.perform_async(status.id, { 'redraft' => redraft }) }
    end
  end
end
