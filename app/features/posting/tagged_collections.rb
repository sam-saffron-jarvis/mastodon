# frozen_string_literal: true

module Posting::TaggedCollections
  STATUS_ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  FEATURED_COLLECTION = 'FeaturedCollection'
  private_constant :STATUS_ID_TYPE, :FEATURED_COLLECTION

  def self.kept_status_id(raw_id)
    id = STATUS_ID_TYPE.serialize(raw_id)
    return if id.nil?

    Qsql.source.with(connection_owner: ApplicationRecord) { |db| Queries::KeptStatusId.call(db, id:) }
  rescue ActiveModel::RangeError
    nil
  end

  def self.resolve(status_id, collection)
    Status.write { |db| Queries::Resolve.call(db, id: status_id, collection_id: collection.id, now: Time.now.utc.floor(6)) }
  end

  def self.build(status, collection)
    TaggedObject.new(status:, object: collection, ap_type: FEATURED_COLLECTION,
                     uri: ActivityPub::TagManager.instance.uri_for(collection))
  end

  def self.attach_collections(status, collections)
    return if collections.empty?

    records = collections.uniq.map { |collection| build(status, collection) }
    Status.write { |db| attach(db, status.id, records) }
  end

  def self.reconcile_scan(db, status, previous:, current:)
    records = current.uniq
    if status.persisted?
      attach(db, status.id, records.select(&:new_record?))
      remove(db, status.id, previous - records)
    end
    status.preload_tagged_objects(records)
  end

  def self.replace_from_federation(status, collections)
    records = collections.uniq.map { |collection| build(status, collection) }.uniq(&:uri)
    uris = records.map(&:uri).to_set
    Status.write do |db|
      # Serialize with Resolve, then read in a fresh statement: a resolver may
      # have filled an object slot without its URI after the inbox loaded tags.
      row = StatusGraphQueries::LockStatus.call(db, id: status.id)
      raise Mastodon::Persistence::RecordNotFound unless row && !row.deleted_at && status.stored_identity?(row)

      existing = StatusGraphQueries::TaggedObjectsForStatus.call(db, status_id: status.id)
      remove(db, status.id, existing.reject { |tag| uris.include?(tag.uri) })
      attach(db, status.id, records, refresh: true)
    end
    status.preload_tagged_objects(records)
  end

  def self.attach(db, status_id, records, refresh: false)
    return if records.empty?

    query = refresh ? Queries::Attach.variant(:refresh) : Queries::Attach
    rows = query.call(db, status_id:, object_ids: records.map(&:object_id), uris: records.map(&:uri), now: Time.now.utc.floor(6))
    by_uri = rows.index_by(&:uri)
    records.each do |record|
      record.status_id = status_id
      record.assign_attributes(by_uri.fetch(record.uri).to_h)
    end
  end

  def self.remove(db, status_id, records)
    ids = records.filter_map(&:id)
    Queries::DeleteByIds.call(db, status_id:, ids:) unless ids.empty?
  end
  private_class_method :remove
end
