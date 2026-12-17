# frozen_string_literal: true

class FabricatedStatusPin < StatusPin
  attr_accessor :id, :created_at, :updated_at

  def save!
    account.save! if account.new_record?
    status.save! if status.new_record?
    row = StatusPins.pin!(account:, status_id: status.id, created_at:)
    self.id = row.id
    self.created_at = row.created_at
    self.updated_at = row.updated_at
    self
  end
end

Fabricator(:status_pin, from: FabricatedStatusPin) do
  account { Fabricate.build(:account) }
  status { |attrs| Fabricate.build(:status, account: attrs[:account], visibility: :public) }
end
