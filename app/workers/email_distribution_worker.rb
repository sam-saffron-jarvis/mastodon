# frozen_string_literal: true

class EmailDistributionWorker
  include Sidekiq::Worker
  include Redisable

  sidekiq_options lock: :until_executed, lock_ttl: 1.day.to_i

  def perform(account_id)
    return unless Rails.application.config.x.email_subscriptions && Setting.email_subscriptions

    account = Account.find(account_id)
    return unless account.user_can?(:manage_email_subscriptions) && account.user_email_subscriptions_enabled?

    queued_ids = with_redis do |redis|
      key = "email_subscriptions:#{account.id}:next_batch"
      redis.smembers(key).tap { |ids| redis.srem(key, ids) unless ids.empty? }
    end
    return if queued_ids.empty?

    return unless EmailSubscription.confirmed_for_account?(account.id)

    status_ids = Status.read do |db|
      NotificationDelivery::Queries::EmailStatusIds.call(db, account_id: account.id, ids: queued_ids)
    end
    return if status_ids.empty?

    EmailSubscription.each_confirmed_id(account.id) do |subscription_id|
      EmailSubscriptionMailer.with(subscription_id: subscription_id).notification(status_ids).deliver_later
    end
  rescue Mastodon::Persistence::RecordNotFound
    nil
  end
end
