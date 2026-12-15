# frozen_string_literal: true

class PostProcessMediaWorker
  include Sidekiq::Worker

  sidekiq_options retry: 1, dead: false

  sidekiq_retries_exhausted do |msg|
    media_attachment_id = msg['args'].first

    MediaAttachment.find(media_attachment_id).set_processing_state!(:failed)

    Sidekiq.logger.error("Processing media attachment #{media_attachment_id} failed with #{msg['error_message']}")
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  def perform(media_attachment_id)
    media_attachment = MediaAttachment.find(media_attachment_id)
    media_attachment.set_processing_state!(:in_progress)
    media_attachment.file.reprocess!(:original)
    media_attachment.finish_processing!
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
