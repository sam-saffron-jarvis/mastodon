# frozen_string_literal: true

module Posting::Destroy
  def self.call(status)
    return status if status.destroyed?

    if status.persisted?
      Status.write do |db, transaction|
        row = StatusGraphQueries::LockStatus.call(db, id: status.id)
        next unless row

        status.refresh_for_destruction!(row)
        AccountConversations::RemoveStatus.call(status)
        status.quote&.destroy
        FavouriteRepository.destroy_for_status(status)
        BookmarkRepository.destroy_for_status(status)
        Posting::Queries::DeleteStatus.call(db, id: status.id)
        StatusGraphQueries::DeleteStatusTags.call(db, status_id: status.id)
        StatusGraphQueries::DeletePreviewCardsStatus.call(db, status_id: status.id)
        update_counters(db, transaction, status)
        transaction.after_commit { announce_removal(status) }
      end
    end

    status.mark_destroyed
  end

  def self.update_counters(db, transaction, status)
    return if status.direct_visibility?

    stat = Posting::Queries::DecrementAuthorStatusCount.call(db, account_id: status.account_id)
    author = status.loaded_author
    if stat && author.respond_to?(:preload_account_stat)
      transaction.after_commit { author.preload_account_stat(AccountStat.instantiate(stat.to_h)) }
    end

    if status.reblog_of_id
      StatusGraphQueries::DecrementStatusStatCount.call(db, status_id: status.reblog_of_id, replies_delta: 0, reblogs_delta: 1)
      status.loaded_reblog&.reset_status_stat
    end
    if status.in_reply_to_id && status.distributable?
      StatusGraphQueries::DecrementStatusStatCount.call(db, status_id: status.in_reply_to_id, replies_delta: 1, reblogs_delta: 0)
      status.loaded_thread&.reset_status_stat
    end
  end
  private_class_method :update_counters

  def self.announce_removal(status)
    return unless Mastodon::Feature.fasp_enabled?
    return unless status.account_indexable? && status.public_visibility?

    Fasp::AnnounceContentLifecycleEventWorker.perform_async(status.uri, 'delete')
  end
  private_class_method :announce_removal
end
