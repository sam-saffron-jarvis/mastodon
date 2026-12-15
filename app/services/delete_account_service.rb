# frozen_string_literal: true

class DeleteAccountService < BaseService
  include Payloadable

  ASSOCIATIONS_ON_PURGE = %w(
    account_notes
    account_pins
    active_relationships
    aliases
    block_relationships
    blocked_by_relationships
    collections
    collection_items
    conversation_mutes
    conversations
    custom_filters
    domain_blocks
    featured_tags
    follow_requests
    list_accounts
    migrations
    mute_relationships
    muted_by_relationships
    notifications
    owned_lists
    passive_relationships
    report_notes
    scheduled_statuses
    status_pins
    tag_follows
    generated_annual_reports
  ).freeze

  # The following associations have no important side-effects
  # in callbacks and all of their own associations are secured
  # by foreign keys, making them safe to delete without loading
  # into memory
  ASSOCIATIONS_WITHOUT_SIDE_EFFECTS = %w(
    account_notes
    account_pins
    conversation_mutes
    conversations
    domain_blocks
    featured_tags
    list_accounts
    migrations
    mute_relationships
    muted_by_relationships
    notifications
    owned_lists
    scheduled_statuses
    status_pins
    tag_follows
    generated_annual_reports
  ).freeze

  ASSOCIATIONS_ON_DESTROY = %w(
    reports
    targeted_moderation_notes
    targeted_reports
  ).freeze

  # The retired Mute model's two directions keep their entries in the lists
  # above (order preserved); purge_association maps them to plain statements,
  # because they were already deleted without callbacks.
  MUTE_ASSOCIATIONS = %w(
    mute_relationships
    muted_by_relationships
  ).freeze

  # Suspend or remove an account and remove as much of its data
  # as possible. If it's a local account and it has not been confirmed
  # or never been approved, then side effects are skipped and both
  # the user and account records are removed fully. Otherwise,
  # it is controlled by options.
  # @param [Account]
  # @param [Hash] options
  # @option [Boolean] :reserve_email Keep user record. Only applicable for local accounts
  # @option [Boolean] :reserve_username Keep account record
  # @option [Boolean] :skip_side_effects Side effects are ActivityPub and streaming API payloads
  # @option [Boolean] :skip_activitypub Skip sending ActivityPub payloads. Implied by :skip_side_effects
  # @option [Time]    :suspended_at Only applicable when :reserve_username is true
  # @option [RelationshipSeveranceEvent] :relationship_severance_event Event used to record severed relationships not initiated by the user
  def call(account, **options)
    @account = account
    @options = { reserve_username: true, reserve_email: true }.merge(options)

    if @account.local? && @account.user_unconfirmed_or_pending?
      @options[:reserve_email]     = false
      @options[:reserve_username]  = false
      @options[:skip_side_effects] = true
    end

    @options[:skip_activitypub] = true if @options[:skip_side_effects]

    record_severed_relationships!
    distribute_activities!
    purge_content!
    fulfill_deletion_request!
  end

  private

  def distribute_activities!
    return if skip_activitypub?

    if @account.local?
      delete_actor!
    elsif @account.activitypub?
      reject_follows!
      undo_follows!
    end
  end

  def reject_follows!
    # When deleting a remote account, the account obviously doesn't
    # actually become deleted on its origin server, i.e. unlike a
    # locally deleted account it continues to have access to its home
    # feed and other content. To prevent it from being able to continue
    # to access toots it would receive because it follows local accounts,
    # we have to force it to unfollow them.

    Follow.outgoing_batches(@account.id).each do |edges|
      ActivityPub::DeliveryWorker.push_bulk(edges) do |follow|
        [serialize_payload(follow, ActivityPub::RejectFollowSerializer).to_json, follow.target_account_id, @account.inbox_url]
      end
    end
  end

  def undo_follows!
    # When deleting a remote account, the account obviously doesn't
    # actually become deleted on its origin server, but following relationships
    # are severed on our end. Therefore, make the remote server aware that the
    # follow relationships are severed to avoid confusion and potential issues
    # if the remote account gets un-suspended.

    Follow.incoming_batches(@account.id).each do |edges|
      ActivityPub::DeliveryWorker.push_bulk(edges) do |follow|
        [serialize_payload(follow, ActivityPub::UndoFollowSerializer).to_json, follow.account_id, @account.inbox_url]
      end
    end
  end

  def purge_user!
    return if !@account.local? || @account.user.nil?

    if keep_user_record?
      @account.user.disable!
      Invite.write { |db| InviteQueries::DeleteUnused.call(db, user_id: @account.user.id) }
    else
      @account.user.destroy
    end
  end

  def purge_content!
    purge_user!
    purge_profile!
    purge_statuses!
    purge_mentions!
    purge_media_attachments!
    purge_polls!
    purge_generated_notifications!
    purge_favourites!
    purge_bookmarks!
    purge_feeds!
    purge_other_associations!

    # This needs to happen *after* delivery of `Delete` activities is scheduled
    @account.reach_filter&.destroy

    # Severance snapshots survive suspensions; both account FKs cascade on
    # hard deletion. They have no callbacks that need a row-by-row teardown.
    @account.destroy unless keep_account_record?
  end

  PURGE_BATCH_SIZE = 1_000
  PURGE_STATEMENTS = {
    'account_notes' => AccountPurgeQueries::DeleteAccountNotes,
    'account_pins' => AccountPurgeQueries::DeleteAccountPins,
    'conversations' => AccountPurgeQueries::DeleteConversations,
    'domain_blocks' => AccountPurgeQueries::DeleteDomainBlocks,
    'migrations' => AccountPurgeQueries::DeleteMigrations,
    'notifications' => AccountPurgeQueries::DeleteNotifications,
    'status_pins' => AccountPurgeQueries::DeleteStatusPins,
    'generated_annual_reports' => AccountPurgeQueries::DeleteGeneratedAnnualReports,
  }.freeze

  def purge_statuses!
    reported_status_ids.each_slice(PURGE_BATCH_SIZE) do |ids|
      Account.write { |db| AccountPurgeQueries::PreserveReported.call(db, account_id: @account.id, ids:) }
    end

    each_purge_batch(AccountPurgeQueries::Statuses, Status, retained: reported_status_ids) do |statuses|
      BatchedRemoveStatusService.new.call(statuses, skip_side_effects: skip_side_effects?)
    end
  end

  def each_purge_batch(query, model, **params)
    args = params.merge(account_id: @account.id, limit: PURGE_BATCH_SIZE)
    loop do
      statement = args.key?(:after_id) ? query.variant(:after) : query
      rows = Account.read { |db| statement.call(db, **args) }
      break if rows.empty?

      yield rows.map { |row| model.instantiate(row.to_h.stringify_keys) }
      break if rows.size < PURGE_BATCH_SIZE

      args[:after_id] = rows.last.id
    end
  end

  def delete_batches(query, **params)
    loop do
      count = Account.write { |db| query.call(db, account_id: @account.id, limit: PURGE_BATCH_SIZE, **params) }
      break if count < PURGE_BATCH_SIZE
    end
  end

  def purge_mentions!
    delete_batches(AccountPurgeQueries::DeleteMentions, retained: reported_status_ids)
  end

  def purge_media_attachments!
    MediaAttachment.each_for_account(@account.id) do |media_attachment|
      next if keep_account_record? && reported_status_ids.include?(media_attachment.status_id)

      media_attachment.destroy
    end
  end

  def purge_polls!
    delete_batches(AccountPurgeQueries::DeletePolls, retained: reported_status_ids)
  end

  def purge_generated_notifications!
    # By deleting polls and statuses without callbacks, we've left behind
    # polymorphically associated notifications generated by this account

    delete_batches(AccountPurgeQueries::DeleteSentNotifications)
    delete_batches(AccountPurgeQueries::DeleteSentRequests)
  end

  def purge_favourites!
    FavouriteRepository.each_purge_batch(@account.id) do |ids|
      Account.write { |db| AccountPurgeQueries::DecrementFavourites.call(db, ids:) }
      Chewy.strategy.current.update(StatusesIndex, ids) if Chewy.enabled?
      Rails.cache.delete_multi(ids.flat_map { |id| ["v3:statuses/#{id}", "statuses/show:v3:statuses/#{id}"] })
    end
  end

  def purge_bookmarks!
    BookmarkRepository.each_account_batch(@account.id) do |bookmarks|
      Chewy.strategy.current.update(StatusesIndex, bookmarks.map(&:status_id)) if Chewy.enabled?
      BookmarkRepository.purge_batch(@account.id, bookmarks.map(&:id))
    end
  end

  def purge_other_associations!
    associations_for_destruction.each do |association_name|
      case association_name
      when 'custom_filters'
        FilterRepository.new(@account).purge!
      when 'follow_requests'
        FollowRequests.purge_outgoing!(@account.id)
      when 'list_accounts'
        purge_list_accounts!
      when 'owned_lists'
        purge_owned_lists!
      else
        purge_association(association_name)
      end
    end
  end

  def purge_list_accounts!
    purge_list_batches!(ListQueries::PurgeMembershipIds, ListQueries::PurgeMembershipBatch)
  end

  def purge_owned_lists!
    # Unlike ordinary list destroy, account purge skips callbacks. Delete the
    # parents as a batch and let the FK delete their remaining memberships.
    purge_list_batches!(ListQueries::PurgeOwnedIds, ListQueries::PurgeOwnedBatch)
  end

  def purge_list_batches!(select_ids, delete_batch)
    ListQueries.db do |db|
      # These infrequent teardown queries do not need named prepares. Use
      # fresh primary-key pages, then delete exactly the selected IDs as stock
      # in_batches.delete_all does, without a transaction spanning batches.
      db = db.unprepared
      account_id = @account.id
      after_id = nil
      loop do
        ids = if after_id
                select_ids.variant(:after).call(db, account_id:, after_id:)
              else
                select_ids.call(db, account_id:)
              end
        break if ids.empty?

        delete_batch.call(db, account_id:, ids:)
        break if ids.size < ListQueries::PURGE_BATCH_SIZE

        after_id = ids.last
      end
    end
  end

  def purge_feeds!
    return unless @account.local?

    FeedManager.instance.clean_feeds!(:home, [@account.id])
    # Match the stock unordered association pluck, not the sorted traversal
    # used by other Lists callers. This is the sole owned-feed cleanup here.
    ids = ListQueries.db { |db| ListQueries::PurgeFeedIds.call(db.unprepared, account_id: @account.id) }
    FeedManager.instance.clean_feeds!(:list, ids)
  end

  def purge_profile!
    # If the account is going to be destroyed
    # there is no point wasting time updating
    # its values first

    return unless keep_account_record?

    if @options[:suspended_at]
      @account.suspended_at      = @options[:suspended_at]
      @account.suspension_origin = :local
    else
      @account.requested_deletion_at ||= Time.now.utc
    end

    @account.silenced_at         = nil
    @account.locked              = false
    @account.memorial            = false
    @account.discoverable        = false
    @account.trendable           = false
    @account.display_name        = ''
    @account.note                = ''
    @account.fields              = []
    @account.statuses_count      = 0
    @account.followers_count     = 0
    @account.following_count     = 0
    @account.moved_to_account    = nil
    @account.reviewed_at         = nil
    @account.requested_review_at = nil
    @account.also_known_as       = []
    @account.avatar.destroy
    @account.header.destroy
    @account.avatar_description = ''
    @account.header_description = ''
    @account.save!
  end

  def fulfill_deletion_request!
    @account.deletion_request&.destroy
  end

  def purge_association(association_name)
    # Alias purge was already callback-free, unlike dependent Account destroy.
    return AccountAliases.purge(@account.id) if association_name == 'aliases'

    # featured_tags is a value record with a repository, not an association.
    return FeaturedTags.destroy_for_account(@account) if association_name == 'featured_tags'
    return TagFollows.destroy_for_account(@account) if association_name == 'tag_follows'

    # The ScheduledStatus model and its association are retired, but the purge
    # step keeps its position in ASSOCIATIONS_ON_PURGE. The replacement is the
    # same account-scoped batched delete the association issued.
    return NativeScheduledStatus.delete_all_for_account(@account.id) if association_name == 'scheduled_statuses'

    # Keep both retired model branches in their stock association slots.
    case association_name
    when 'conversation_mutes'
      ConversationMutes.purge(@account.id)
    when *MUTE_ASSOCIATIONS
      purge_mute_association(association_name)
    when 'reports'
      each_purge_batch(ReportQueries::FiledForPurge, Report) { |reports| reports.each(&:destroy) }
    when 'targeted_reports'
      each_purge_batch(ReportQueries::TargetingForPurge, Report) { |reports| reports.each(&:destroy) }
    when 'report_notes'
      ReportNote.authored_by(@account.id).each(&:destroy)
    when 'targeted_moderation_notes'
      AccountModerationNote.delete_about_accounts([@account.id])
    when 'active_relationships', 'passive_relationships'
      query = association_name == 'active_relationships' ? AccountPurgeQueries::OutgoingFollows : AccountPurgeQueries::IncomingFollows
      each_purge_batch(query, Follow) { |batch| batch.each(&:destroy) }
    when 'block_relationships', 'blocked_by_relationships'
      query = association_name == 'block_relationships' ? AccountPurgeQueries::OutgoingBlocks : AccountPurgeQueries::IncomingBlocks
      each_purge_batch(query, Block) { |batch| batch.each(&:destroy) }
    when *ASSOCIATIONS_WITHOUT_SIDE_EFFECTS
      delete_batches(PURGE_STATEMENTS.fetch(association_name))
    else
      @account.public_send(association_name).each(&:destroy)
    end
  end

  def purge_mute_association(association_name)
    if association_name == 'mute_relationships'
      NativeMute.purge_owner(@account.id)
    else
      NativeMute.purge_target(@account.id)
    end
  end

  def delete_actor!
    ActivityPub::DeliveryWorker.push_bulk(delivery_inboxes, limit: 1_000) do |inbox_url|
      [delete_actor_json, @account.id, inbox_url]
    end

    ActivityPub::LowPriorityDeliveryWorker.push_bulk(low_priority_delivery_inboxes, limit: 1_000) do |inbox_url|
      [delete_actor_json, @account.id, inbox_url]
    end
  end

  def record_severed_relationships!
    return if relationship_severance_event.nil?

    each_purge_batch(AccountPurgeQueries::OutgoingFollows, Follow) do |follows|
      # NOTE: these follows are passive with regards to the local accounts
      relationship_severance_event.import_from_passive_follows!(follows)
    end

    each_purge_batch(AccountPurgeQueries::IncomingFollows, Follow) do |follows|
      # NOTE: these follows are active with regards to the local accounts
      relationship_severance_event.import_from_active_follows!(follows)
    end
  end

  def delete_actor_json
    @delete_actor_json ||= serialize_payload(@account, ActivityPub::DeleteActorSerializer, signer: @account, always_sign: true).to_json
  end

  def delivery_inboxes
    @delivery_inboxes ||= Relationships::Follows::Audience.inboxes(@account.id) + Relay.enabled.for_account(@account.id).pluck(:inbox_url)
  end

  def low_priority_delivery_inboxes
    inboxes = Account.inboxes - delivery_inboxes
    inboxes = @account.reach_filter.filter_inboxes(inboxes) if @account.reach_filter.present?
    inboxes
  end

  def reported_status_ids
    @reported_status_ids ||= Report.open_evidence_ids(@account.id)
  end

  def associations_for_destruction
    if keep_account_record?
      ASSOCIATIONS_ON_PURGE
    else
      ASSOCIATIONS_ON_PURGE + ASSOCIATIONS_ON_DESTROY
    end
  end

  def keep_user_record?
    @options[:reserve_email]
  end

  def keep_account_record?
    @options[:reserve_username]
  end

  def skip_side_effects?
    @options[:skip_side_effects]
  end

  def skip_activitypub?
    @options[:skip_activitypub]
  end

  def relationship_severance_event
    @options[:relationship_severance_event]
  end
end
