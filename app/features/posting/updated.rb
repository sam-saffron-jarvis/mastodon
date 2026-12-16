# frozen_string_literal: true

module Posting::Updated
  def self.call(status)
    TriggerWebhookWorker.perform_async('status.updated', 'Status', status.id) if status.local?

    return unless Mastodon::Feature.fasp_enabled?
    return unless status.account_indexable? && status.public_visibility?

    Fasp::AnnounceContentLifecycleEventWorker.perform_async(status.uri, 'update')
  end
end
