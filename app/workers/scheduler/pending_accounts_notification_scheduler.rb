# frozen_string_literal: true

class Scheduler::PendingAccountsNotificationScheduler
  include Sidekiq::Worker
  include Redisable

  sidekiq_options retry: 0

  def perform
    resume_at_user_id = redis.get('pending_accounts_notification_scheduler:resume_at_user_id')&.to_i

    # Only check accounts that have not generated a confirmation e-mail, as those will use the regular flow.
    account_ids = []
    UserRegistration::ReviewQueue.each_notice(after_id: resume_at_user_id) do |registration|
      account_ids << registration.account_id
      resume_at_user_id = registration.id + 1
    end

    notify_staff_about_pending_accounts!(account_ids) unless account_ids.empty?
    redis.set('pending_accounts_notification_scheduler:resume_at_user_id', resume_at_user_id, ex: 1.week)
  end

  private

  def notify_staff_about_pending_accounts!(account_ids)
    StaffNotifications.each_subscriber_id(:manage_users, 'notification_emails.pending_account') do |account_id|
      AdminMailer.with(recipient_id: account_id).new_pending_accounts(account_ids).deliver_later
    end
  end
end
