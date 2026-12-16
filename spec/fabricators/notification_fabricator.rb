# frozen_string_literal: true

class FabricatedNotification < Notification
  def save!
    set_from_account if from_account_id.nil?
    account_record = instance_variable_get(:@account)
    account_record.save! if account_record&.new_record? && account_id.nil?
    self.account_id ||= account_record&.id
    from_record = instance_variable_get(:@from_account)
    from_record.save! if from_record&.new_record? && from_account_id.nil?
    self.from_account_id ||= from_record&.id
    Notifications.record!(self)
  end
end

Fabricator(:notification, from: FabricatedNotification) do
  activity fabricator: :status
  account { Fabricate.build(:account) }
end
