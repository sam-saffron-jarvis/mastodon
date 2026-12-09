# frozen_string_literal: true

class RemoveFeaturedTagWorker
  include Sidekiq::Worker

  def perform(account_id, featured_tag_id)
    featured_tag = FeaturedTags.find(featured_tag_id) || raise(ActiveRecord::RecordNotFound)
    RemoveFeaturedTagService.new.call(Account.find(account_id), featured_tag)
  rescue ActiveRecord::RecordNotFound
    true
  end
end
