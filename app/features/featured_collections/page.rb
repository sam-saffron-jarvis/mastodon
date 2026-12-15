# frozen_string_literal: true

# Fetch a single extra visible row for Link headers, not an unfiltered count
# of the owner's collections. The offset is a row offset, not a page number.
class FeaturedCollections::Page < Data.define(:records, :more)
  def self.owned(account_id:, public_only:, offset:, limit:)
    query = FeaturedCollections::Queries::OwnedPage
    query = query.variant(:public_only) if public_only
    rows = Collection.read { |db| query.call(db, account_id:, offset:, limit: limit + 1) }
    with_tags(rows, limit)
  end

  def self.featuring(account_id:, offset:, limit:)
    rows = Collection.read { |db| FeaturedCollections::Queries::FeaturingPage.call(db, account_id:, offset:, limit: limit + 1) }
    with_tags(rows, limit)
  end

  def self.with_tags(rows, limit)
    records = rows.first(limit).map { |row| Collection.instantiate(row.to_h) }
    ids = records.filter_map(&:tag_id).uniq
    tags = ids.empty? ? {} : Tag.where(id: ids).index_by(&:id)
    records.each { |record| record.preload_tag(tags[record.tag_id]) }
    new(records, rows.length > limit)
  end
  private_class_method :with_tags
end
