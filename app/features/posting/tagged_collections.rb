# frozen_string_literal: true

module Posting::TaggedCollections
  STATUS_ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :STATUS_ID_TYPE

  def self.kept_status_id(raw_id)
    id = STATUS_ID_TYPE.serialize(raw_id)
    return if id.nil?

    Qsql.source.with(connection_owner: ApplicationRecord) { |db| Queries::KeptStatusId.call(db, id:) }
  rescue ActiveModel::RangeError
    nil
  end

  def self.resolve(status_id, collection)
    # Resolve from the current kept status after the network request. A row
    # with no matched tag means the status is still eligible for a new link.
    row = Status.read { |db| Queries::ResolutionTarget.call(db, id: status_id, collection_id: collection.id) }
    return unless row

    tag = if row.id
            TaggedObject.instantiate(row.to_h.except(:kept_status_id))
          else
            TaggedObject.new(status_id:, object_id: collection.id, object_type: 'Collection').preload_object(collection)
          end
    tag.ap_type = 'FeaturedCollection'
    tag.save!
  end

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
