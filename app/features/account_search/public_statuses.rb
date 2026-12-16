# frozen_string_literal: true

module AccountSearch::PublicStatuses
  BATCH_SIZE = 1_000

  def self.indexability(account_id)
    Account.read { |db| AccountSearch::Queries::Indexability.call(db, id: account_id) }
  end

  def self.enqueue_sync(account_id, indexable:)
    return unless Chewy.enabled?

    worker = indexable ? AddToPublicStatusesIndexWorker : RemoveFromPublicStatusesIndexWorker
    worker.perform_async(account_id)
  end

  def self.import(account_id)
    return unless Chewy.enabled?

    after_id = 0
    loop do
      rows = Status.read do |db|
        StatusGraphQueries::PublicIndexPage.call(db, account_id:, after_id:, limit: BATCH_SIZE)
      end
      break if rows.empty?

      after_id = rows.last.id
      PublicStatusesIndex.import(rows.map { |row| Status.instantiate(row.to_h) })
      break if rows.length < BATCH_SIZE
    end
  end

  def self.remove(account_id)
    return unless Chewy.enabled?

    PublicStatusesIndex.filter(term: { account_id: }).delete_all
  end
end
