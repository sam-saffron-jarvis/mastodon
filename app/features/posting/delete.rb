# frozen_string_literal: true

module Posting::Delete
  def self.call(status, redraft:)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |_db, transaction|
      # Only the transaction that first discards the kept row may enqueue its
      # removal. The worker owns physical deletion, counts, and federation.
      raise Mastodon::Persistence::RecordNotFound unless status.discard

      StatusPin.for_status(status.id)&.destroy
      status.account.statuses_count -= 1
      transaction.after_commit { RemovalWorker.perform_async(status.id, { 'redraft' => redraft }) }
    end
  end
end
