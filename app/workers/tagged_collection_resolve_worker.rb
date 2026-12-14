# frozen_string_literal: true

class TaggedCollectionResolveWorker
  include Sidekiq::Worker
  include ExponentialBackoff
  include JsonLdHelper

  sidekiq_options queue: 'pull', retry: 7

  STATUS_ID_TYPE = ActiveModel::Type::Integer.new(limit: 8)
  private_constant :STATUS_ID_TYPE

  def perform(status_id, uri, options = {})
    id = kept_status_id(status_id)
    return if id.nil?

    collection = ActivityPub::TagManager.instance.uri_to_resource(uri, Collection)
    collection ||= ActivityPub::FetchRemoteFeaturedCollectionService.new.call(uri, request_id: options['request_id'])
    return if collection.nil?

    status = Status.find_by(id: id)
    return if status.nil?

    existing = status.tagged_objects.find { |tagged_object| tagged_object.object_type == 'Collection' && tagged_object.object_id == collection.id }
    if existing
      existing.ap_type = 'FeaturedCollection'
      existing.save!
    else
      tagged_object = TaggedObject.new(status_id: id, ap_type: 'FeaturedCollection', object_id: collection.id, object_type: 'Collection')
      tagged_object.preload_object(collection)
      tagged_object.save!
    end
  rescue Mastodon::UnexpectedResponseError => e
    response = e.response

    raise(e) unless response_error_unsalvageable?(response)
  end

  private

  def kept_status_id(status_id)
    id = STATUS_ID_TYPE.serialize(status_id)
    return if id.nil?

    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      TaggedCollectionStatusQueries::KeptId.call(db, id:)
    end
  rescue ActiveModel::RangeError
    nil
  end
end
