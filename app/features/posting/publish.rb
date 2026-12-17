# frozen_string_literal: true

# Service-level effects for an immediate post. Capture the finished post, not
# the service's mutable request state, when an enclosing transaction is open.
module Posting::Publish
  extend Redisable

  EMAIL_DISTRIBUTION_DELAY = 5.minutes.freeze
  EMAIL_DISTRIBUTION_TTL = 1.hour.to_i

  def self.call(status)
    ApplicationRecord.current_transaction.after_commit do
      ProcessHashtagsService.new.call(status)
      Trends.tags.register(status)
      LinkCrawlWorker.perform_async(status.id)
      DistributionWorker.perform_async(status.id)
      send_email_subscriptions(status)
      ActivityPub::DistributionWorker.perform_async(status.id)
      poll = status.poll
      PollExpirationNotifyWorker.perform_at(poll.expires_at, poll.id) if poll&.expires_at
      quote = status.quote
      ActivityPub::QuoteRequestWorker.perform_async(quote.id) if quote&.quoted_status.present? && !quote.quoted_status.local?
      ActivityTracker.increment('activity:interactions') if status.reply? && status.account_id != status.in_reply_to_account_id
    end
  end

  def self.send_email_subscriptions(status)
    return unless Rails.application.config.x.email_subscriptions && Setting.email_subscriptions &&
      status.public_visibility? && (!status.reply? || status.in_reply_to_account_id == status.account_id) &&
      status.account.user_can?(:manage_email_subscriptions) && status.account.user_email_subscriptions_enabled?

    # Group posts from the same account into one delayed email batch.
    key = "email_subscriptions:#{status.account_id}:next_batch"
    redis.sadd(key, status.id)
    redis.expire(key, EMAIL_DISTRIBUTION_TTL)
    EmailDistributionWorker.perform_in(EMAIL_DISTRIBUTION_DELAY, status.account_id)
  end
  private_class_method :send_email_subscriptions
end
