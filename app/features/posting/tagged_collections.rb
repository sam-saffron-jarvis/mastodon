# frozen_string_literal: true

module Posting::TaggedCollections
  def self.build(status, collection)
    TaggedObject.new(status:, object: collection, ap_type: 'FeaturedCollection',
                     uri: ActivityPub::TagManager.instance.uri_for(collection))
  end

  def self.persist_assigned(status_id, records)
    records.each do |record|
      next if record.persisted?

      record.status_id = status_id
      record.save!
    end
  end

  def self.reconcile_scan(db, status, previous:, current:)
    if status.persisted?
      persist_assigned(status.id, current)
      removed_ids = (previous - current).filter_map(&:id)
      Posting::TaggedCollections::Queries::DeleteByIds.call(db, ids: removed_ids) unless removed_ids.empty?
    end
    status.preload_tagged_objects(current.uniq)
  end

  def self.replace_from_federation(status, collections)
    existing = status.tagged_objects
    by_uri = existing.index_by(&:uri)
    seen = Set.new

    kept = collections.uniq.filter_map do |collection|
      uri = ActivityPub::TagManager.instance.uri_for(collection)
      next unless seen.add?(uri)

      tag = by_uri[uri] || TaggedObject.new(status_id: status.id)
      tag.assign_attributes(object_type: collection.class.name, object_id: collection.id, uri:, ap_type: 'FeaturedCollection')
      tag.save!
      tag
    end

    existing.each { |tag| tag.destroy unless seen.include?(tag.uri) }
    status.preload_tagged_objects(kept)
  end
end
