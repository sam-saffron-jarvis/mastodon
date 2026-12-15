# frozen_string_literal: true

class RemovalWorker
  include Sidekiq::Worker

  def perform(status_id, options = {})
    RemoveStatusService.new.call(Status.find_including_discarded!(status_id), **options.symbolize_keys)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
