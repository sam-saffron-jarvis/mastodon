# frozen_string_literal: true

class LocalNotificationWorker
  include Sidekiq::Worker

  def perform(receiver_account_id, activity_id, activity_class_name, type = nil, options = {})
    receiver = Account.find(receiver_account_id)
    if activity_class_name == FavouriteEntry::ACTIVITY_TYPE
      activity = FavouriteRepository.fetch_entry(activity_id)
      return true unless activity

      notifications = Notification.where(account: receiver, activity_type: activity_class_name, activity_id: activity.id, type: type)
    elsif activity_class_name == FollowRequests::ACTIVITY_TYPE
      activity = FollowRequests.find(activity_id)
      return true unless activity

      notifications = Notification.where(account: receiver, activity_id: activity_id, activity_type: activity_class_name, type: type)
    else
      activity = activity_class_name.constantize.find(activity_id)
      notifications = Notification.where(account: receiver, activity: activity, type: type)
    end

    # For most notification types, only one notification should exist, and the older one is
    # preferred. For updates, such as when a status is edited, the new notification
    # should replace the previous ones.
    if %w(update quoted_update collection_update).include?(type)
      notifications.in_batches.delete_all
    elsif notifications.any?
      return
    end

    NotifyService.new.call(receiver, type || activity_class_name.underscore, activity, **options.symbolize_keys)
  rescue ActiveRecord::RecordNotFound
    true
  end
end
