# frozen_string_literal: true

class ProcessHashtagsService < BaseService
  def call(status, raw_tags = [])
    @status        = status
    @account       = status.account
    @raw_tags      = status.local? ? Extractor.extract_hashtags(status.text) : raw_tags
    @previous_tags = status.tags.to_a
    @current_tags  = []

    assign_tags!
    update_featured_tags!
  end

  private

  def assign_tags!
    @status.tags = @current_tags = Tag.find_or_create_by_names(@raw_tags)
  end

  def update_featured_tags!
    return unless @status.distributable?

    added_tags = @current_tags - @previous_tags

    FeaturedTags.increment_for(@account, added_tags.map(&:id), @status.created_at) unless added_tags.empty?

    removed_tags = @previous_tags - @current_tags

    unless removed_tags.empty?
      FeaturedTags.for_tag_ids(@account, removed_tags.map(&:id)).each do |featured_tag|
        FeaturedTags.decrement(featured_tag, @status)
      end
    end
  end
end
