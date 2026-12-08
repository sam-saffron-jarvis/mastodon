# frozen_string_literal: true

class FabricatedBookmark < BookmarkEntry
  def save!
    account.save! if account.new_record?
    status.save! if status.new_record?
    entry = BookmarkRepository.create_or_find!(account: account, status: status)
    self.id = entry.id
    self.created_at = entry.created_at
    self.updated_at = entry.updated_at
    self.status = entry.status
  end
end

Fabricator(:bookmark, from: FabricatedBookmark) do
  account { Fabricate.build(:account) }
  status { Fabricate.build(:status) }
end
