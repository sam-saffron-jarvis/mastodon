# frozen_string_literal: true

# One representative plus the historical sample for its group. The
# notification can be a page occurrence or a single inbox notification.
class NotificationGroup < Data.define(:group_key, :sample_accounts, :notifications_count, :notification, :most_recent_notification_id, :pagination_data)
  extend ActiveModel::Naming
  alias read_attribute_for_serialization public_send

  def initialize(notification:, sample_accounts:, group_key: nil, notifications_count: nil, most_recent_notification_id: nil, pagination_data: nil)
    super
  end

  delegate :type,
           :target_status,
           :target_collection,
           :report,
           :account_relationship_severance_event,
           :account_warning,
           :generated_annual_report,
           to: :notification, prefix: false
end
