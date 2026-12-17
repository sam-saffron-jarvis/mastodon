# frozen_string_literal: true

class ActivityPub::FetchFeaturedTagsCollectionService < BaseService
  include JsonLdHelper

  def call(account, url)
    return if url.blank? || account.suspended? || account.local?

    @account = account
    @json    = fetch_resource(url, on_behalf_of: local_follower)

    return unless supported_context?(@json)

    @items, = collection_items(@json, max_items: FeaturedTag::LIMIT, max_pages: FeaturedTag::LIMIT, reference_uri: @account.uri, on_behalf_of: local_follower)
    process_items(@items)
  end

  private

  def process_items(items)
    return if items.nil?

    names            = items.filter_map { |item| item['type'] == 'Hashtag' && item['name']&.delete_prefix('#') }.take(FeaturedTag::LIMIT)
    tags             = names.index_by { |name| HashtagNormalizer.new.normalize(name) }
    normalized_names = tags.keys

    FeaturedTags.destroy_excluding_tag_names(@account, normalized_names)

    FeaturedTags.for_tag_names(@account, normalized_names, order: :id).each do |featured_tag|
      FeaturedTags.update_name!(featured_tag, tags.delete(featured_tag.tag.name))
    end

    tags.each_value do |name|
      FeaturedTags.create!(@account, name)
    end
  end

  def local_follower
    return @local_follower if defined?(@local_follower)

    @local_follower = Relationships::Follows::Audience.local_follower(@account.id, available: true)
  end
end
