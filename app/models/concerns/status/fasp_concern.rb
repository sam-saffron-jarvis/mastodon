# frozen_string_literal: true

# Callback bodies included by the plain Status class.
module Status::FaspConcern
  private

  def announce_new_content_to_subscribed_fasp
    return unless Mastodon::Feature.fasp_enabled?
    return unless account_indexable? && public_visibility?

    store_uri if uri.nil?
    Fasp::AnnounceContentLifecycleEventWorker.perform_async(uri, 'new')
  end

  def announce_updated_content_to_subscribed_fasp
    return unless Mastodon::Feature.fasp_enabled?
    return unless account_indexable? && public_visibility?

    Fasp::AnnounceContentLifecycleEventWorker.perform_async(uri, 'update')
  end

  def announce_deleted_content_to_subscribed_fasp
    return unless Mastodon::Feature.fasp_enabled?
    return unless account_indexable? && public_visibility?

    Fasp::AnnounceContentLifecycleEventWorker.perform_async(uri, 'delete')
  end

  def announce_trends_to_subscribed_fasp
    return unless Mastodon::Feature.fasp_enabled?
    return unless account_indexable?

    candidate_id, trend_source =
      if reblog_of_id
        [reblog_of_id, 'reblog']
      elsif in_reply_to_id
        [in_reply_to_id, 'reply']
      end
    Fasp::AnnounceTrendWorker.perform_async(candidate_id, trend_source) if candidate_id
  end
end
