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

    StatusSearchSource.each_account_public_document_batch(account_id, limit: BATCH_SIZE) do |documents|
      PublicStatusesIndex.import(documents)
    end
  end

  def self.remove(account_id)
    return unless Chewy.enabled?

    PublicStatusesIndex.filter(term: { account_id: }).delete_all
  end
end
