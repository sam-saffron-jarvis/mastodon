# frozen_string_literal: true

module Notification::Groups
  extend ActiveSupport::Concern

  # `set_group_key!` needs to be updated if this list changes
  GROUPABLE_NOTIFICATION_TYPES = %i(favourite reblog follow admin.sign_up).freeze
  MAXIMUM_GROUP_SPAN_HOURS = 12

  def set_group_key!
    return if filtered? || GROUPABLE_NOTIFICATION_TYPES.exclude?(type)

    type_prefix = case type
                  when :favourite, :reblog
                    [type, target_status&.id].join('-')
                  when :follow, :'admin.sign_up'
                    type
                  else
                    raise NotImplementedError
                  end
    redis_key   = "notif-group/#{account.id}/#{type_prefix}"
    hour_bucket = activity.created_at.utc.to_i / 1.hour.to_i

    # Reuse previous group if it does not span too large an amount of time
    previous_bucket = redis.get(redis_key).to_i
    hour_bucket = previous_bucket if hour_bucket < previous_bucket + MAXIMUM_GROUP_SPAN_HOURS

    # We do not concern ourselves with race conditions since we use hour buckets
    redis.set(redis_key, hour_bucket, ex: MAXIMUM_GROUP_SPAN_HOURS.hours.to_i)

    self.group_key = "#{type_prefix}-#{hour_bucket}"
  end

  class_methods do
    def by_group_key(group_key)
      if group_key&.start_with?('ungrouped-')
        where(id: group_key.delete_prefix('ungrouped-').to_i)
      else
        where(group_key: group_key)
      end
    end

    def paginate_groups(limit, pagination_order, grouped_types: nil)
      raise ArgumentError unless %i(asc desc).include?(pagination_order)

      all.paginate_groups(limit, pagination_order, grouped_types: grouped_types)
    end

    def paginate_groups_by_max_id(limit, max_id: nil, since_id: nil, grouped_types: nil)
      all.paginate_groups_by_max_id(limit, max_id: max_id, since_id: since_id, grouped_types: grouped_types)
    end

    def paginate_groups_by_min_id(limit, max_id: nil, min_id: nil, grouped_types: nil)
      all.paginate_groups_by_min_id(limit, max_id: max_id, min_id: min_id, grouped_types: grouped_types)
    end

    def to_a_grouped_paginated_by_id(limit, options = {})
      all.to_a_grouped_paginated_by_id(limit, options)
    end
  end
end
