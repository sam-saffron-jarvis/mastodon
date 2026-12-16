# frozen_string_literal: true

class BootstrapTimelineService < BaseService
  def call(source_account)
    @source_account = source_account

    autofollow_inviter!
    notify_staff!
  end

  private

  def autofollow_inviter!
    return unless @source_account&.user&.invite&.autofollow?

    FollowService.new.call(@source_account, @source_account.user.invite.user.account)
  end

  def notify_staff!
    StaffNotifications.each_account_id(:manage_users) do |account_id|
      LocalNotificationWorker.perform_async(account_id, @source_account.id, 'Account', 'admin.sign_up')
    end
  end
end
