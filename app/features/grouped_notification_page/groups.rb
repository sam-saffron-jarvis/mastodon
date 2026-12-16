# frozen_string_literal: true

# Selection filters decide which groups appear. Historical counts and samples
# deliberately see a different range and include previously hidden senders.
class GroupedNotificationPage::Groups
  # Try to keep this consistent with `app/javascript/mastodon/models/notification_group.ts`
  SAMPLE_ACCOUNTS_SIZE = 8

  def self.load(notifications, pagination_range: nil)
    return [] if notifications.empty?

    group_keys = notifications.filter_map(&:display_group_key)
    groups_data, accounts_map = load_group_details(notifications.first.account_id, group_keys, pagination_range:)

    notifications.map do |notification|
      if (key = notification.display_group_key)
        detail = groups_data.fetch(key)
        pagination_data = { min_id: detail.min_id, latest_notification_at: detail.latest_at } if pagination_range

        NotificationGroup.new(
          notification: notification,
          group_key: key,
          sample_accounts: detail.sample_account_ids.filter_map { |id| accounts_map[id] },
          notifications_count: detail.notifications_count,
          most_recent_notification_id: detail.latest_id,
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

  class << self
    private

    def load_group_details(account_id, group_keys, pagination_range:)
      return [{}, {}] if group_keys.empty?

      range = StatusGraph::Record::ID_RANGE
      query = GroupedNotificationPage::Queries::GroupDetails
      lower_id = [pagination_range&.begin || 0, range.begin].max
      binds = { viewer_id: account_id, group_keys: group_keys.uniq, lower_id:, sample_size: SAMPLE_ACCOUNTS_SIZE }
      if pagination_range&.end && range.cover?(pagination_range.end)
        query = query.variant(pagination_range.exclude_end? ? :exclusive : :inclusive)
        binds[:upper_id] = pagination_range.end
      end

      HomeTimelineDatabase.with do |db|
        details = query.call(db, **binds)
        ids = details.values.flat_map(&:sample_account_ids).uniq
        authors = pagination_range ? TimelineAuthor.load(db, ids) : HomeStatusPage.load_authors(db, ids)
        [details, authors]
      end
    end
  end
end
