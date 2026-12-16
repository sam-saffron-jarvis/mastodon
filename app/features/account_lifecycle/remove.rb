# frozen_string_literal: true

# Physical removal, also used by CLI pruning. This is not account suspension
# or the content purge performed when a username must remain reserved.
module AccountLifecycle::Remove
  def self.call(account)
    return false if account.destroyed?

    cleanup_before_delete(account)
    cleanup_best_effort(account.id)
    return true if account.destroyed?

    # Private notes and both sides of inbox rows cascade here. The same
    # keys remove requests and permissions: no surviving count to refresh,
    # and no stale sender snapshot that could erase a reassigned notice.
    account.delete
    AccountSearch::PublicStatuses.enqueue_sync(account.id, indexable: false) if account.indexable?
    AccountLifecycle::Discoverability.after_commit(account, :destroy)
    account
  end

  def self.cleanup_before_delete(account)
    id = account.id

    FeedManager.instance.clean_feeds!(:home, [id])
    # Owned lists cascade in SQL, but their Redis feeds do not.
    FeedManager.instance.clean_feeds!(:list, Lists::List.owned_ids(id))
    FollowRequests.destroy_outgoing!(id)
    TagFollows.destroy_dependents(account_id: id)
    NativeMute.destroy_for_account(account)
    AccountAliases.destroy_for_account(account)
    BookmarkRepository.destroy_for_account(account)
    FavouriteRepository.destroy_for_account(account)
    account.collections.each(&:destroy!)
    account.collection_items.each(&:destroy!)
  end
  private_class_method :cleanup_before_delete

  def self.cleanup_best_effort(id)
    # Statuses, polls, mentions, and email subscriptions cascade from the account delete.
    cleanup_dependency(AccountWarning) { AccountWarning.issued_by(id).each(&:destroy) }
    cleanup_dependency(MediaAttachment) { MediaAttachment.each_for_account(id, &:destroy) }
    cleanup_dependency(Report) { Report.filed_by_account(id).each(&:destroy) }
    cleanup_dependency(Report) { Report.targeting_account(id).each(&:destroy) }
    cleanup_dependency(AccountDeletionRequest) { AccountDeletionRequest.delete_for_account(id) }
    cleanup_dependency(FollowRecommendationSuppression) { FollowRecommendationSuppression.remove_for_accounts([id]) }
    cleanup_dependency(Follow) { Follow.each_outgoing(id, &:destroy) }
    cleanup_dependency(Follow) { Follow.each_incoming(id, &:destroy) }
    cleanup_dependency(Block) { Block.outgoing(id).each(&:destroy) }
    cleanup_dependency(Block) { Block.incoming(id).each(&:destroy) }
    cleanup_dependency(BulkImport) { BulkImport.delete_for_account(id) }
  end
  private_class_method :cleanup_best_effort

  def self.cleanup_dependency(klass)
    yield
  rescue StandardError => e
    Rails.logger.warn("account dependent cleanup #{klass} failed: #{e.class}: #{e.message}")
  end
  private_class_method :cleanup_dependency
end
