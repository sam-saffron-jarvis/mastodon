# frozen_string_literal: true

class NotifyOfCollectionUpdateService
  def call(collection, changed: nil)
    changed = significantly_changed?(collection) if changed.nil?
    return unless changed

    collection.collection_items.accepted.find_each do |collection_item|
      next unless collection_item.account&.local?

      LocalNotificationWorker.perform_async(collection_item.account_id, collection.id, collection.class.name, 'collection_update')
    end
  end

  private

  def significantly_changed?(collection)
    # If the collection is brand new, we don't need to look at its members
    return false unless collection.respond_to?(:previously_new_record?)
    return false if collection.previously_new_record?
    return false unless collection.respond_to?(:attribute_previously_changed?)

    # Only notify of change to description or name
    %i(description description_html name sensitive tag_id).any? { |attr| collection.attribute_previously_changed?(attr) }
  end
end
