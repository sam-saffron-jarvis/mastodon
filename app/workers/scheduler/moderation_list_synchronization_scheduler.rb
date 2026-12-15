# frozen_string_literal: true

class Scheduler::ModerationListSynchronizationScheduler
  include Sidekiq::Worker

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 6.hours.to_i

  def perform
    return unless Mastodon::Feature.moderation_subscriptions_enabled?
    return unless update_lists!

    ProcessModerationListsService.new.call

    mail_suggestions!
  end

  private

  def update_lists!
    ModerationSubscription.for_synchronization.map do |subscription|
      ModerationSubscriptionSyncService.new.call(subscription)
    end.any?
  end

  def mail_suggestions!
    ids = ModerationSuggestion.new_suggestion_ids
    return if ids.empty?

    User.each_with_permissions(:manage_federation) do |user|
      next unless user.settings['notification_emails.moderation_suggestions']

      AdminMailer.with(recipient_id: user.account_id).new_moderation_suggestions.deliver_later
    end

    ModerationSuggestion.mark_mailed!(ids)
  end
end
