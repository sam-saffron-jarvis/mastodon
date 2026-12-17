# frozen_string_literal: true

module Posting::Idempotency
  extend Redisable
  extend Lockable

  Result = Data.define(:status, :replayed)
  TTL = 1.hour.to_i

  def self.call(account_id, key, scheduled:)
    return Result.new(status: yield, replayed: false) if key.blank?

    with_redis_lock("idempotency:lock:status:#{account_id}:#{key}") do
      cache_key = "idempotency:status:#{account_id}:#{key}"
      if (id = redis.get(cache_key))
        Result.new(status: find_owned!(account_id, id, scheduled:), replayed: true)
      else
        status = yield
        redis.setex(cache_key, TTL, status.id)
        Result.new(status:, replayed: false)
      end
    end
  end

  def self.find_owned!(account_id, id, scheduled:)
    if scheduled
      NativeScheduledStatus.find_owned!(account_id, id)
    else
      Status.find_for_account!(account_id, id)
    end
  end
  private_class_method :find_owned!
end
