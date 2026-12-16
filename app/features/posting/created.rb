# frozen_string_literal: true

module Posting::Created
  def self.call(status, pending_quote: false)
    status.reset_active_mentions
    TriggerWebhookWorker.perform_async('status.created', 'Status', status.id) if status.local?

    # These are separate post-commit writes. Failure in a related counter
    # must not undo the post, webhook or the author's completed increment.
    unless status.direct_visibility?
      status.account&.increment_count!(:statuses_count, status_created_at: status.created_at)
      status.reblog&.increment_count!(:reblogs_count) if !pending_quote && status.reblog?
      status.thread&.increment_count!(:replies_count) if status.in_reply_to_id && status.distributable?
    end

    store_uri(status) if status.local?
    ActivityTracker.increment('activity:statuses:local') if status.local? && status.distributable?
    announce_to_fasp(status)
  end

  def self.store_uri(status)
    return unless status.uri.nil?

    uri = ActivityPub::TagManager.instance.uri_for(status)
    # After commit, the same named statement can use PostgreSQL autocommit.
    Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      Posting::Queries::StoreUri.call(db, id: status.id, uri:)
    end
    status.record_stored_uri!(uri)
  end
  private_class_method :store_uri

  def self.announce_to_fasp(status)
    return unless Mastodon::Feature.fasp_enabled?
    return unless status.account_indexable?

    if status.public_visibility?
      store_uri(status) if status.uri.nil?
      Fasp::AnnounceContentLifecycleEventWorker.perform_async(status.uri, 'new')
    end

    if status.reblog_of_id
      Fasp::AnnounceTrendWorker.perform_async(status.reblog_of_id, 'reblog')
    elsif status.in_reply_to_id
      Fasp::AnnounceTrendWorker.perform_async(status.in_reply_to_id, 'reply')
    end
  end
  private_class_method :announce_to_fasp
end
