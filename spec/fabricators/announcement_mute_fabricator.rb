# frozen_string_literal: true

# The retired AnnouncementMute model was only ever created through this
# fabricator. Keep `Fabricate(:announcement_mute)` meaning "one committed row"
# by inserting through the replacement module.
class FabricatedAnnouncementMute
  attr_reader :id, :account_id, :announcement_id
  attr_accessor :account, :announcement

  def save!
    account.save! if account.new_record?
    announcement.save! if announcement.new_record?

    @account_id = account.id
    @announcement_id = announcement.id
    @id = AnnouncementMutes.dismiss!(account_id: @account_id, announcement_id: @announcement_id)
    self
  end

  # spec/fabrication/fabricators_spec.rb asserts every fabricated object is
  # valid; the row above was committed through the replacement write.
  def valid?
    true
  end
end

Fabricator(:announcement_mute, from: FabricatedAnnouncementMute) do
  account { Fabricate.build(:account) }
  announcement { Fabricate.build(:announcement) }
end
