# frozen_string_literal: true

class UpdateCollectionService
  UPDATEABLE_PARAMS = %w(name description language sensitive discoverable tag_id).freeze

  TRACKED_ATTRIBUTES = %i(description description_html name sensitive tag_id).freeze

  def call(collection, params)
    @collection = collection
    before = TRACKED_ATTRIBUTES.to_h { |attribute| [attribute, @collection.public_send(attribute)] }
    @collection.update!(params)
    @changed_attributes = TRACKED_ATTRIBUTES.select { |attribute| @collection.public_send(attribute) != before[attribute] }

    notify_about_update
    distribute_update_activity
  end

  private

  def distribute_update_activity
    return unless relevant_attributes_changed?

    ActivityPub::CollectionRawDistributionWorker.perform_async(activity_json, @collection.id)
  end

  def notify_about_update
    NotifyOfCollectionUpdateService.new.call(@collection, changed: @changed_attributes.any?)
  end

  def activity_json
    ActiveModelSerializers::SerializableResource.new(@collection, serializer: ActivityPub::UpdateFeaturedCollectionSerializer, adapter: ActivityPub::Adapter).to_json
  end

  def relevant_attributes_changed?
    (@changed_attributes.map(&:to_s) & UPDATEABLE_PARAMS).any?
  end
end
