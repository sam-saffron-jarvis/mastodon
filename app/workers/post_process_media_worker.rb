# frozen_string_literal: true

class PostProcessMediaWorker
  include Sidekiq::Worker

  sidekiq_options retry: 1, dead: false

  sidekiq_retries_exhausted do |msg|
    media_attachment_id = msg['args'].first

    MediaProcessing.fail!(media_attachment_id)

    Sidekiq.logger.error("Processing media attachment #{media_attachment_id} failed with #{msg['error_message']}")
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  def perform(media_attachment_id)
    MediaProcessing.transcode!(MediaAttachment.find(media_attachment_id))
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
