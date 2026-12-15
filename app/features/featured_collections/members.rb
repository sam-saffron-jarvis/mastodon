# frozen_string_literal: true

# A collection can have unsaved items before it has an ID. Keep just those
# drafts here. Re-read persisted members in position order on each enumeration
# so a service writing through another instance is immediately visible.
class FeaturedCollections::Members
  include Enumerable

  def initialize(collection, drafts: [])
    @collection = collection
    @drafts = drafts
  end

  def drafts
    @drafts.select(&:new_record?)
  end

  def each(&block)
    return enum_for(:each) unless block

    if @collection.persisted?
      rows = CollectionItem.read { |db| FeaturedCollections::Queries::CollectionItemsFor.call(db, collection_id: @collection.id) }
      rows.each { |row| block.call(CollectionItem.instantiate(row.to_h).preload_collection(@collection)) }
    end
    drafts.each(&block)
  end

  def size
    return drafts.size unless @collection.persisted?

    CollectionItem.read { |db| FeaturedCollections::Queries::MemberCount.call(db, collection_id: @collection.id) } + drafts.size
  end

  def count(*args, &block)
    args.empty? && !block ? size : super
  end

  def last = to_a.last

  def build(attributes)
    item = CollectionItem.new(attributes, collection: @collection)
    @drafts << item
    item
  end

  def create(account:, position: nil)
    CollectionItem.create(collection: @collection, account:, position:)
  end

  def create!(attributes)
    CollectionItem.create!(attributes, collection: @collection)
  end

  def fetch!(id)
    key = CollectionItem.cast_id(id)
    row = CollectionItem.read { |db| FeaturedCollections::Queries::MemberById.call(db, collection_id: @collection.id, id: key) } if key
    raise Mastodon::Persistence::RecordNotFound unless row

    CollectionItem.instantiate(row.to_h).preload_collection(@collection)
  end

  def by_uri(uri)
    return if uri.blank?

    row = CollectionItem.read { |db| FeaturedCollections::Queries::MemberByUri.call(db, collection_id: @collection.id, uri:) }
    CollectionItem.instantiate(row.to_h).preload_collection(@collection) if row
  end

  def approved_for(account)
    row = CollectionItem.read do |db|
      FeaturedCollections::Queries::LocalApproval.call(db, collection_id: @collection.id, account_id: account.id, accepted: CollectionItem::STATES.index('accepted'))
    end
    CollectionItem.instantiate(row.to_h).preload_collection(@collection).preload_account(account) if row
  end

  def prune_missing!(uris)
    CollectionItem.write do |db|
      removed = FeaturedCollections::Queries::PruneMissing.call(db, collection_id: @collection.id, uris:)
      FeaturedCollections::Queries::IncrementCollectionItemCount.call(db, collection_id: @collection.id, delta: -removed.size) if removed.any?
    end
  end
end
