# frozen_string_literal: true

class Scheduler::PendingAccountsNotificationScheduler
  include Sidekiq::Worker
  include Redisable

  sidekiq_options retry: 0

  def perform
    resume_at_user_id = redis.get('pending_accounts_notification_scheduler:resume_at_user_id')&.to_i

    # Only check accounts that have not generated a confirmation e-mail, as those will use the regular flow.
    users = User.pending.where(confirmation_sent_at: nil).to_a
    users.select! { |user| resume_at_user_id.nil? || user.id > resume_at_user_id }
    users.sort_by!(&:id)

    unless users.empty?
      notify_staff_about_pending_accounts!(users.map(&:account))
      resume_at_user_id = users.last.id + 1
    end

    redis.set('pending_accounts_notification_scheduler:resume_at_user_id', resume_at_user_id, ex: 1.week)
  end

  private

  def notify_staff_about_pending_accounts!(accounts)
    account_ids = accounts.map(&:id)
    User.those_who_can(:manage_users).find_each do |u|
      next unless u.allows_pending_account_emails?

      AdminMailer.with(recipient_id: u.account_id).new_pending_accounts(account_ids).deliver_later
    end
  end
end
