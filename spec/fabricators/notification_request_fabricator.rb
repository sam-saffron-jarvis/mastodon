# frozen_string_literal: true

class FabricatedNotificationRequest < NotificationRequest
  def save!
    account.save! if account&.new_record? && account_id.nil?
    from_account.save! if from_account&.new_record? && from_account_id.nil?
    last_status.save! if last_status&.new_record? && last_status_id.nil?
    self.account_id ||= account&.id
    self.from_account_id ||= from_account&.id
    self.last_status_id ||= last_status&.id
    entry = NotificationRequests.record_filtered!(account_id:, from_account_id:, last_status_id:)
    assign_attributes(id: entry.id, notifications_count: entry.notifications_count, created_at: entry.created_at,
                      updated_at: entry.updated_at, account_id: entry.account_id,
                      from_account_id: entry.from_account_id, last_status_id: entry.last_status_id)
    self
  end
end

Fabricator(:notification_request, from: FabricatedNotificationRequest) do
  account
  from_account { Fabricate.build(:account) }
  last_status { Fabricate.build(:status) }
end
