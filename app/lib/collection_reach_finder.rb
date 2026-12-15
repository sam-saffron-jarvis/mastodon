# frozen_string_literal: true

class CollectionReachFinder < AccountReachFinder
  def initialize(collection)
    @collection = collection
    super(@collection.account)
  end

  def inboxes
    (super + collection_member_inboxes).uniq
  end

  private

  def collection_member_inboxes
    urls = @collection.accounts.select(&:activitypub?).filter_map(&:preferred_inbox_url).uniq
    DeliveryFailureTracker.without_unavailable(urls)
  end
end
