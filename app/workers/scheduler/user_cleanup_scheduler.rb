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
    StatusCleanup::Discarded.each_expired_batch(cutoff: DISCARDED_STATUSES_MAX_AGE_DAYS.days.ago) do |ids|
      RemovalWorker.push_bulk(ids) { |id| [id, { 'immediate' => true, 'skip_streaming' => true }] }
    end
  end

  def clean_unconfirmed_email_subscriptions!
    EmailSubscription.delete_expired_unconfirmed(UNCONFIRMED_ACCOUNTS_MAX_AGE_DAYS.days.ago)
  end
end
