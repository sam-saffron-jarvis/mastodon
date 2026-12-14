# frozen_string_literal: true

class NotificationGroup < ActiveModelSerializers::Model
  attributes :group_key, :sample_accounts, :notifications_count, :notification, :most_recent_notification_id, :pagination_data

  # Try to keep this consistent with `app/javascript/mastodon/models/notification_group.ts`
  SAMPLE_ACCOUNTS_SIZE = 8

  def self.from_notifications(notifications, pagination_range: nil, grouped_types: nil, direct: false)
    return [] if notifications.empty?

    grouped_types = grouped_types.presence&.map(&:to_sym) || Notification::GROUPABLE_NOTIFICATION_TYPES

    grouped_notifications = notifications.filter { |notification| notification.group_key.present? && grouped_types.include?(notification.type) }
    group_keys = grouped_notifications.pluck(:group_key)

    data_loader = direct ? :load_direct_groups_data : :load_groups_data
    groups_data = send(data_loader, notifications.first.account_id, group_keys, pagination_range: pagination_range)
    account_ids = groups_data.values.flat_map { |data| data[1] }.uniq
    accounts_map = if account_ids.empty?
                     {}
                   elsif direct
                     HomeTimelineDatabase.with { |db| HomeStatusPage.load_authors(db, account_ids) }
                   else
                     Account.where(id: account_ids).index_by(&:id)
                   end

    notifications.map do |notification|
      if notification.group_key.present? && grouped_types.include?(notification.type)
        most_recent_notification_id, sample_account_ids, count, *raw_pagination_data = groups_data[notification.group_key]

        pagination_data = raw_pagination_data.empty? ? nil : { min_id: raw_pagination_data[0], latest_notification_at: raw_pagination_data[1] }

        NotificationGroup.new(
          notification: notification,
          group_key: notification.group_key,
          sample_accounts: sample_account_ids.map { |id| accounts_map[id] },
          notifications_count: count,
          most_recent_notification_id: most_recent_notification_id,
          pagination_data: pagination_data
        )
      else
        pagination_data = pagination_range.blank? ? nil : { min_id: notification.id, latest_notification_at: notification.created_at }

        NotificationGroup.new(
          notification: notification,
          group_key: "ungrouped-#{notification.id}",
          sample_accounts: [notification.from_account],
          notifications_count: 1,
          most_recent_notification_id: notification.id,
          pagination_data: pagination_data
        )
      end
    end
  end

  delegate :type,
           :target_status,
           :target_collection,
           :report,
           :account_relationship_severance_event,
           :account_warning,
           :generated_annual_report,
           to: :notification, prefix: false

  class << self
    private

    # Group summaries use the explicit Notification queries.
    def load_direct_groups_data(account_id, group_keys, pagination_range:)
      return {} if group_keys.empty?

      query = NativeNotificationQueries::GroupDetails
      binds = { viewer_id: account_id, group_keys: group_keys.uniq, lower_id: pagination_range&.begin || 0, sample_size: SAMPLE_ACCOUNTS_SIZE }
      if pagination_range&.end
        query = query.variant(pagination_range.exclude_end? ? :exclusive : :inclusive)
        binds[:upper_id] = pagination_range.end
      end

      HomeTimelineDatabase.with do |db|
        query.call(db, **binds).transform_values do |row|
          result = [row.latest_id, row.sample_account_ids, row.notifications_count]
          result.concat([row.min_id, row.latest_at]) if pagination_range
          result
        end
      end
    end

    def load_groups_data(account_id, group_keys, pagination_range: nil)
      return {} if group_keys.empty?

      query = NativeNotificationQueries::GroupDetails
      binds = { viewer_id: account_id, group_keys: group_keys.uniq, lower_id: pagination_range&.begin || 0, sample_size: SAMPLE_ACCOUNTS_SIZE }
      if pagination_range&.end
        query = query.variant(pagination_range.exclude_end? ? :exclusive : :inclusive)
        binds[:upper_id] = pagination_range.end
      end

      HomeTimelineDatabase.with do |db|
        query.call(db, **binds).transform_values do |row|
          result = [row.latest_id, row.sample_account_ids, row.notifications_count]
          result.concat([row.min_id, row.latest_at]) if pagination_range
          result
        end
      end
    end
  end
end
