# frozen_string_literal: true

# Remote-account repair. Rows with a lifecycle
# (e.g. follows and statuses) still go through their domain writers. The
# purpose-built bulk transfers do not load an entire graph to change one FK.
module Account::Merging
  module_function

  def call(from:, into:)
    old_id = from.id
    id = into.id
    raise ArgumentError, 'expected two persisted accounts' unless old_id && id && old_id != id

    move(Status, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    move(StatusPin, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    move(MediaAttachment, account_id: old_id) { |row| row.update!(account_id: id) }
    move(Poll, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    move(Report, account_id: old_id) { |row| row.update!(account_id: id) }
    move(Tombstone, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    FavouriteRepository.reattribute(old_id, id)
    move(Follow, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    FollowRequests.reassign!(old_id, id, :outgoing)
    move(Block, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    NativeMute.reattribute(:account_id, old_id, id)
    move(AccountModerationNote, account_id: old_id) { |row| row.update!(account_id: id) }
    AccountPin.reassign_outgoing!(old_id, id)
    move(AccountStat, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    AccountMerge::Transfer.call(from_id: old_id, into: id)
    PollVoteRepository.reassign_account(old_id, id)
    move(Mention, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    AccountNote.reassign_outgoing!(old_id, id)
    move(FollowRecommendationSuppression, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    move(Appeal, account_id: old_id) { |row| row.update_attribute(:account_id, id) }
    TagFollows.merge_to!(from:, into:)
    move(Quote, account_id: old_id) { |row| row.update_attribute(:account_id, id) }

    move(Notification, from_account_id: old_id) { |row| row.update_attribute(:from_account_id, id) }
    move(NotificationPermission, from_account_id: old_id) { |row| row.update_attribute(:from_account_id, id) }
    move(NotificationRequest, from_account_id: old_id) { |row| row.update_attribute(:from_account_id, id) }
    move(Follow, target_account_id: old_id) { |row| row.update_attribute(:target_account_id, id) }
    FollowRequests.reassign!(old_id, id, :incoming)
    move(Block, target_account_id: old_id) { |row| row.update_attribute(:target_account_id, id) }
    NativeMute.reattribute(:target_account_id, old_id, id)
    move(AccountModerationNote, target_account_id: old_id) { |row| row.update!(target_account_id: id) }
    AccountPin.reassign_incoming!(old_id, id)
    AccountNote.reassign_incoming!(old_id, id)
    move(AccountWarning, target_account_id: old_id) { |row| row.update!(target_account_id: id) }
    move(CanonicalEmailBlock, reference_account_id: old_id) { |row| row.update_attribute(:reference_account_id, id) }
    move(SeveredRelationship, local_account_id: old_id) { |row| row.update_attribute(:local_account_id, id) }
    move(SeveredRelationship, remote_account_id: old_id) { |row| row.update_attribute(:remote_account_id, id) }
    move(Quote, quoted_account_id: old_id) { |row| row.update_attribute(:quoted_account_id, id) }

    Rails.cache.delete_matched("followers_hash:#{id}:*")
    Rails.cache.delete_matched("relationships:#{id}:*")
    Rails.cache.delete_matched("relationships:*:#{id}")
  end

  # A duplicate relationship must not abort all subsequent rows. Recover only
  # after rolling back this row's savepoint.
  def move(model, ownership)
    column, owner = ownership.first
    model.where(ownership).each do |record|
      raise ArgumentError, "#{model} returned an unrelated #{column}" unless record.public_send(column) == owner

      Account.transaction(requires_new: true) { yield record }
    rescue Mastodon::Persistence::RecordNotUnique
      next
    end
  end
  private_class_method :move
end
