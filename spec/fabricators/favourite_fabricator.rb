# frozen_string_literal: true

class FabricatedFavourite < FavouriteEntry
  def save!
    account.save! if account.new_record?
    status.save! if status.new_record?
    entry = FavouriteRepository.create!(account: account, status: status)
    self.id = entry.id
    self.created_at = entry.created_at
    self.status = entry.status
  end
end

Fabricator(:favourite, from: FabricatedFavourite) do
  account { Fabricate.build(:account) }
  status { Fabricate.build(:status) }
end
