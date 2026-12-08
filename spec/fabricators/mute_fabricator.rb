# frozen_string_literal: true

class FabricatedMute < NativeMute::Mute
  def save!
    account.save! if account.new_record?
    target_account.save! if target_account.new_record?

    row = NativeMute.create!(
      account: account,
      target_account: target_account,
      hide_notifications: hide_notifications,
      expires_at: expires_at
    )

    self.id = row.id
    self.account_id = account.id
    self.target_account_id = target_account.id
    self.hide_notifications = row.hide_notifications
    self.expires_at = row.expires_at
    self
  end
end

Fabricator(:mute, from: FabricatedMute) do
  account { Fabricate.build(:account) }
  target_account { Fabricate.build(:account) }
end
