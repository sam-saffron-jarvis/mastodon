# frozen_string_literal: true

class TagRelationshipsPresenter
  attr_reader :following_map, :featuring_map

  def initialize(tags, current_account_id = nil, db: nil, **options)
    if current_account_id.nil?
      @following_map = {}
      @featuring_map = {}
    else
      tag_ids = tags.map(&:id)
      @following_map = TagFollows.tag_ids_for_tags(account_id: current_account_id, tag_ids:, db:).index_with(true).merge(options[:following_map] || {})
      @featuring_map = FeaturedTags.tag_ids_for_tags(account_id: current_account_id, tag_ids:, db:).index_with(true).merge(options[:featuring_map] || {})
    end
  end
end
