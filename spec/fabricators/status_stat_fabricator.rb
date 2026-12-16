# frozen_string_literal: true

class FabricatedStatusStat < StatusStat
  def save!
    status.save! if status.new_record?
    self.status_id = status.id
    StatusFixture.counts(self)
  end
end

Fabricator(:status_stat, from: FabricatedStatusStat) do
  status
  replies_count '123'
  reblogs_count '456'
  favourites_count '789'
end
