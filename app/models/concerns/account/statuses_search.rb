# frozen_string_literal: true

module Account::StatusesSearch
  def enqueue_update_public_statuses_index
    if indexable?
      enqueue_add_to_public_statuses_index
    else
      enqueue_remove_from_public_statuses_index
    end
  end

  def enqueue_add_to_public_statuses_index
    return unless Chewy.enabled?

    AddToPublicStatusesIndexWorker.perform_async(id)
  end

  def enqueue_remove_from_public_statuses_index
    return unless Chewy.enabled?

    RemoveFromPublicStatusesIndexWorker.perform_async(id)
  end

  def add_to_public_statuses_index!
    return unless Chewy.enabled?

    after_id = 0
    loop do
      rows = Status.read do |db|
        StatusGraphQueries::PublicIndexPage.call(db, account_id: id, after_id:, limit: 1_000)
      end
      break if rows.empty?

      after_id = rows.last.id
      PublicStatusesIndex.import(rows.map { |row| Status.instantiate(row.to_h) })
      break if rows.length < 1_000
    end
  end

  def remove_from_public_statuses_index!
    return unless Chewy.enabled?

    PublicStatusesIndex.filter(term: { account_id: id }).delete_all
  end
end
