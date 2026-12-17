# frozen_string_literal: true

class FabricatedStatusEdit < StatusEdit
  def save!
    status.save! if status&.new_record?
    account.save! if account&.new_record?
    self.status_id = status.id if status
    self.account_id = account.id if account
    saved = Posting::History.append!(self)
    assign_attributes(saved.attributes)
    self
  end
end

Fabricator(:status_edit, from: FabricatedStatusEdit) do
  status { Fabricate.build(:status) }
end
