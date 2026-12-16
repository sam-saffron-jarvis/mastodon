# frozen_string_literal: true

module NotificationDelivery::Stream
  extend Redisable

  def self.publish(account_id, event)
    return unless subscribed?(account_id)

    redis.publish("timeline:#{account_id}:notifications", { event:, payload: yield }.to_json)
  end

  def self.subscribed?(account_id)
    redis.exists?("subscribed:timeline:#{account_id}") || redis.exists?("subscribed:timeline:#{account_id}:notifications")
  end
end
