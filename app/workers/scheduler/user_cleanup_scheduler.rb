# frozen_string_literal: true

class Scheduler::UserCleanupScheduler
  include Sidekiq::Worker

  UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS = 7
  DISCARDED_STATUSES_MAX_AGE_DAYS = 30

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.day.to_i

  def perform
    UserRegistration::Retention.expire_unconfirmed(before: UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS.days.ago)
    clean_discarded_statuses!
    clean_unconfirmed_email_subscriptions!
  end

  private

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
    EmailSubscription.delete_expired_unconfirmed(UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS.days.ago)
  end
end
