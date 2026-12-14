# frozen_string_literal: true

class RemoveFeaturedTagWorker
  include Sidekiq::Worker

  def perform(account_id, featured_tag_id)
    featured_tag = FeaturedTags.find(featured_tag_id) || raise(Mastodon::Persistence::RecordNotFound)
    RemoveFeaturedTagService.new.call(Account.find(account_id), featured_tag)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
