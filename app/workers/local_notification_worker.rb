# frozen_string_literal: true

class LocalNotificationWorker
  include Sidekiq::Worker

  def perform(receiver_account_id, activity_id, activity_class_name, type = nil, options = {})
    NotificationDelivery::Queued.call(receiver_account_id, activity_id, activity_class_name, type, options)
  end
end
