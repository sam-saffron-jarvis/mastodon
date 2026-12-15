# frozen_string_literal: true

class Scheduler::UserCleanupScheduler
  include Sidekiq::Worker

  UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS = 7
  DISCARDED_STATUSES_MAX_AGE_DAYS = 30

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.day.to_i

  def perform
    clean_unconfirmed_accounts!
    clean_discarded_statuses!
    clean_unconfirmed_email_subscriptions!
  end

  private

  def clean_unconfirmed_accounts!
    cutoff = UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS.days.ago.to_time.getutc.floor(6)
    limit = 1_000
    after_id = nil
    loop do
      accounts = User.transaction do |db|
        # Recheck the age and confirmation status under lock. Account and
        # credential cascades are done only for these still-expired owners.
        rows = UserQueries::LockExpiredRegistrations.call(db, cutoff:, after_id:, limit:)
        next rows if rows.empty?

        # The account locks exclude new FK references. Read the owners again
        # after any lock wait, in case a concurrent reattachment committed first.
        ownership = UserQueries::RegistrationOwnerCounts.call(db, account_ids: rows.map(&:account_id))
        account_ids = ownership.filter_map { |row| row.account_id if row.owner_count == 1 }
        if account_ids.any?
          AccountModerationNoteQueries::DeleteForTargetAccounts.call(db, target_account_ids: account_ids)
          account_ids.each { |account_id| AccountQueries::Delete.call(db, id: account_id) }
        end
        rows
      end
      break if accounts.size < limit

      after_id = accounts.last.id
    end
  end

  def clean_discarded_statuses!
    cutoff = DISCARDED_STATUSES_MAX_AGE_DAYS.days.ago.to_time.getutc.floor(6)
    limit = 1000
    after_id = nil
    query = StatusGraphQueries::OldDiscardedStatusIds
    loop do
      ids = Status.read do |db|
        if after_id
          query.variant(:after).call(db, cutoff: cutoff, limit: limit, after_id: after_id)
        else
          query.call(db, cutoff: cutoff, limit: limit)
        end
      end
      break if ids.empty?

      after_id = ids.last
      RemovalWorker.push_bulk(ids) { |id| [id, { 'immediate' => true, 'skip_streaming' => true }] }
      break if ids.size < limit
    end
  end

  def clean_unconfirmed_email_subscriptions!
    EmailSubscription.unconfirmed.where(created_at: ..UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS.days.ago).find_in_batches do |batch|
      EmailSubscription.where(id: batch.map(&:id)).delete_all
    end
  end
end
