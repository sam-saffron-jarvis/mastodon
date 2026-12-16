# frozen_string_literal: true

module NotificationDelivery::GroupKey
  extend Redisable

  MAXIMUM_SPAN_HOURS = 12

  def self.for(notification)
    type = notification.type
    return if notification.filtered? || Notification::GROUPABLE_NOTIFICATION_TYPES.exclude?(type)

    prefix = %i(favourite reblog).include?(type) ? "#{type}-#{notification.target_status&.id}" : type
    key = "notif-group/#{notification.account_id}/#{prefix}"
    hour = notification.activity.created_at.utc.to_i / 1.hour.to_i
    previous_hour = redis.get(key).to_i
    hour = previous_hour if hour < previous_hour + MAXIMUM_SPAN_HOURS

    # Hour buckets intentionally tolerate simultaneous deliveries.
    redis.set(key, hour, ex: MAXIMUM_SPAN_HOURS.hours.to_i)
    "#{prefix}-#{hour}"
  end
end
