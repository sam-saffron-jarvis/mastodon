# frozen_string_literal: true

# FeaturedTag is a value record and FeaturedTags owns its rows, so there is no
# Fabricate(:featured_tag) factory that can save one. Specs that need a stored
# featured tag use this helper instead; the generated name keeps the fabricator's
# unique-name behaviour.
module FeaturedTagHelpers
  def create_featured_tag(account: nil, tag: nil, name: nil)
    account ||= Fabricate(:account)

    if tag
      record = FeaturedTags.create!(account, tag)
      record = FeaturedTags.update_name!(record, name) if name
      record
    else
      FeaturedTags.create!(account, name || next_featured_tag_name)
    end
  end

  private

  def next_featured_tag_name
    @featured_tag_name_sequence = (@featured_tag_name_sequence || 0) + 1
    "Tag#{@featured_tag_name_sequence}"
  end
end

RSpec.configure do |config|
  config.include FeaturedTagHelpers
  config.before { @featured_tag_name_sequence = 0 }
end
