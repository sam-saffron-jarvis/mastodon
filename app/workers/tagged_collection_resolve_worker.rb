# frozen_string_literal: true

class TaggedCollectionResolveWorker
  include Sidekiq::Worker
  include ExponentialBackoff
  include JsonLdHelper

  sidekiq_options queue: 'pull', retry: 7

  def perform(status_id, uri, options = {})
    id = Posting::TaggedCollections.kept_status_id(status_id)
    return if id.nil?

    collection = ActivityPub::TagManager.instance.uri_to_resource(uri, Collection)
    collection ||= ActivityPub::FetchRemoteFeaturedCollectionService.new.call(uri, request_id: options['request_id'])
    return if collection.nil?

    Posting::TaggedCollections.resolve(id, collection)
  rescue Mastodon::UnexpectedResponseError => e
    response = e.response

    raise(e) unless response_error_unsalvageable?(response)
  end
end
