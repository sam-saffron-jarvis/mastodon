# frozen_string_literal: true

module TagFollowsHelpers
  # Seeds a tag follow through the repository; TagFollow is a value record with
  # no persistence API, so the `:tag_follow` fabricator is gone.
  def create_tag_follow(account:, tag: nil, **tag_attributes)
    tag ||= Fabricate(:tag, **tag_attributes)
    TagFollows.find_or_create!(account:, tag:)
  end
end

RSpec.configure do |config|
  config.include TagFollowsHelpers
end
