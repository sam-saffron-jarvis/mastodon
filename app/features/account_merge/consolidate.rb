# frozen_string_literal: true

# Remote-account repair. Rows with a lifecycle
# (e.g. follows and statuses) still go through their domain writers. The
# purpose-built bulk transfers do not load an entire graph to change one FK.
module AccountMerge::Consolidate
  module_function

  def call(from:, into:)
    reattribute!(from:, into:)
    AccountLifecycle::Remove.call(from)
  end

  def reattribute!(from:, into:)
    old_id = from.id
    id = into.id
    raise ArgumentError, 'expected two persisted accounts' unless old_id && id && old_id != id

    transfer_posts(old_id, id)
    move_rows(MediaAttachment.each_for_account(old_id), :account_id, old_id) { |row| row.update!(account_id: id) }
    move_rows(Poll.each_for_account(old_id), :account_id, old_id) { |row| row.update_attribute(:account_id, id) }
    move_rows(Report.each_filed_by(old_id), :account_id, old_id) { |report| report.reassign_reporter!(into) }
    move_rows(Tombstone.each_for_account(old_id), :account_id, old_id) { |row| row.update_attribute(:account_id, id) }
    FavouriteRepository.reattribute(old_id, id)
    move_rows(Follow.each_outgoing(old_id), :account_id, old_id) { |row| row.update_attribute(:account_id, id) }
    FollowRequests.reassign!(old_id, id, :outgoing)
    move_rows(Block.outgoing(old_id), :account_id, old_id) { |row| row.update_attribute(:account_id, id) }
    NativeMute.reattribute(:account_id, old_id, id)
    AccountPin.reassign_outgoing!(old_id, id)
    AccountStat.reassign_account!(old_id, id)
    AccountMerge::Transfer.call(from_id: old_id, into: id)
    PollVoteRepository.reassign_account(old_id, id)
    AccountNote.reassign_outgoing!(old_id, id)
    suppression = FollowRecommendationSuppression.for_account(old_id)
    move_rows([suppression], :account_id, old_id) { |row| row.reassign_to!(id) } if suppression
    TagFollows.merge_to!(from:, into:)
    Quotes::Persistence.transfer_author(from_id: old_id, into: id)

    reattribute_notification_senders(Notifications, old_id, id)
    reattribute_notification_senders(NotificationPermission, old_id, id)
    reattribute_notification_senders(NotificationRequests, old_id, id)
    move_rows(Follow.each_incoming(old_id), :target_account_id, old_id) { |row| row.update_attribute(:target_account_id, id) }
    FollowRequests.reassign!(old_id, id, :incoming)
    move_rows(Block.incoming(old_id), :target_account_id, old_id) { |row| row.update_attribute(:target_account_id, id) }
    NativeMute.reattribute(:target_account_id, old_id, id)
    AccountPin.reassign_incoming!(old_id, id)
    AccountNote.reassign_incoming!(old_id, id)
    SeveredRelationship.reassign_local_accounts!(old_id, id)
    SeveredRelationship.reassign_remote_accounts!(old_id, id)
    Quotes::Persistence.transfer_target(from_id: old_id, into: id)

    Rails.cache.delete_matched("followers_hash:#{id}:*")
    Rails.cache.delete_matched("relationships:#{id}:*")
    Rails.cache.delete_matched("relationships:*:#{id}")
  end

  def duplicates_of(account)
    return [] if account.uri.blank?

    rows = Account.read { |db| AccountMerge::Queries::DuplicatesByUri.call(db, uri: account.uri, except_id: account.id) }
    rows.map { |row| Account.instantiate(row.account_attributes) }
  end

  def transfer_posts(from_id, into_id)
    query = AccountMerge::Queries::PostIds
    page = Status.read { |db| query.call(db, from_id:) }
    until page.empty?
      page.each do |id|
        Status.write do |db|
          # A discard or another repair can win between the scan and the lock.
          row = StatusGraphQueries::LockStatus.call(db, id:)
          next unless row && row.account_id == from_id && row.deleted_at.nil?

          status = Status.instantiate(row.to_h)
          status.account_id = into_id
          status.save!(validate: false)
        end
      rescue Mastodon::Persistence::RecordNotUnique
        next
      end
      page = Status.read { |db| query.variant(:before).call(db, from_id:, before_id: page.last) }
    end
  end
  private_class_method :transfer_posts

  def reattribute_notification_senders(model, old_id, id)
    model.each_sent_by(old_id) do |row|
      raise ArgumentError, "#{model} returned an unrelated from_account_id" unless row.from_account_id == old_id

      Account.transaction(requires_new: true) { model.reassign_sender!(row, id) }
    rescue Mastodon::Persistence::RecordNotUnique
      next
    end
  end
  private_class_method :reattribute_notification_senders

  # A duplicate relationship must not abort all subsequent rows. Recover only
  # after rolling back this row's savepoint.
  def move_rows(records, column, owner)
    records.each do |record|
      raise ArgumentError, "#{record.class} returned an unrelated #{column}" unless record.public_send(column) == owner

      Account.transaction(requires_new: true) { yield record }
    rescue Mastodon::Persistence::RecordNotUnique
      next
    end
  end
  private_class_method :move_rows
end
