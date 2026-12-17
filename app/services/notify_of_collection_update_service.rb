# frozen_string_literal: true

class NotifyOfCollectionUpdateService
  def call(collection, changed:)
    return unless changed

    ids = CollectionItem.read do |db|
      NotificationDelivery::Queries::LocalCollectionUpdateRecipients.call(db, collection_id: collection.id, accepted: CollectionItem::STATES.index('accepted'))
    end
    ids.each do |id|
      LocalNotificationWorker.perform_async(id, collection.id, collection.class.name, 'collection_update')
    end
  end
end
