# frozen_string_literal: true

class FilteredNotificationCleanupWorker
  include Sidekiq::Worker

  def perform(account_id, from_account_ids)
    sender_ids = Array(from_account_ids).compact.map(&:to_i)
    return if sender_ids.empty?

    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      NotificationMaintenanceQueries::DeleteFilteredForSenders.call(db, account_id: account_id.to_i, from_account_ids: sender_ids)
    end
  end
end
