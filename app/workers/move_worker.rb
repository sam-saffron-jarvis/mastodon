# frozen_string_literal: true

class MoveWorker
  include Sidekiq::Worker

  def perform(source_account_id, target_account_id)
    @source_account = Account.find(source_account_id)
    @target_account = Account.find(target_account_id)

    if @target_account.local? && @source_account.local?
      num_moved = rewrite_follows!
      @source_account.update_count!(:followers_count, -num_moved)
      @target_account.update_count!(:followers_count, num_moved)
    else
      queue_follow_unfollows!
    end

    @deferred_error = nil

    copy_account_notes!
    carry_blocks_over!
    carry_mutes_over!

    raise @deferred_error unless @deferred_error.nil?
  rescue Mastodon::Persistence::RecordNotFound
    true
  end

  private

  def rewrite_follows!
    num_moved = 0

    # First, approve pending follow requests for the new account,
    # this allows correctly processing list memberships with pending
    # follow requests
    FollowRequests.each_for_move(@target_account.id, @source_account.id) do |follow_request|
      add_to_matching_lists!(follow_request.id)

      FollowRequests.authorize!(follow_request)
    end

    local_account_ids = Account.local.pluck(:id)
    target_local_follower_ids = @target_account.followers.local.pluck(:id)
    source_follows = @source_account.passive_relationships.where(account_id: local_account_ids).to_a

    # Then handle accounts that follow both the old and new account
    following_both, remaining = source_follows.partition do |follow|
      target_local_follower_ids.include?(follow.account_id)
    end
    add_to_matching_lists!(following_both.map(&:id)) if following_both.any?

    # Finally, handle the common case of accounts not following the new account
    remaining = remaining.reject { |follow| follow.account_id == @target_account.id }
    remaining.each_slice(1000) do |batch|
      ids = batch.map(&:id)
      ListQueries.db do |db|
        ListQueries::ReassignMembershipsForFollows.call(db, follow_ids: ids, account_id: @target_account.id)
      end
      Follow.write do |db|
        MoveWorkerQueries::ReassignFollows.call(db, ids: ids, target_account_id: @target_account.id)
      end
      num_moved += ids.size

      # Clear any relationship cache, since callbacks are not called
      Rails.cache.delete_multi(batch.flat_map do |follow|
        [
          ['relationships', follow.account_id, follow.target_account_id],
          ['relationships', follow.target_account_id, follow.account_id],
          ['relationships', follow.account_id, @target_account.id],
          ['relationships', @target_account.id, follow.account_id],
        ]
      end)
    end

    num_moved
  end

  def add_to_matching_lists!(follow_ids)
    Lists::Membership.lists_for_follow_ids(Array(follow_ids)).each do |list|
      list.accounts << @target_account
    rescue Mastodon::Persistence::RecordInvalid
      nil
    end
  end

  def source_local_followers
    @source_account
      .passive_relationships
      .where(account_id: Account.local.pluck(:id))
  end

  def queue_follow_unfollows!
    bypass_locked = @target_account.local?

    @source_account.followers.local.select(:id).reorder(nil).find_in_batches do |accounts|
      UnfollowFollowWorker.push_bulk(accounts.map(&:id)) { |follower_id| [follower_id, @source_account.id, @target_account.id, bypass_locked] }
    rescue => e
      @deferred_error = e
    end
  end

  def copy_account_notes!
    AccountNote.each_targeted_note(@source_account.id) do |note, locale|
      text = I18n.with_locale(locale.presence || I18n.default_locale) do
        I18n.t('move_handler.copy_account_note_text', acct: @source_account.acct)
      end

      new_note = AccountNote.find_pair(note.account_id, @target_account.id)
      if new_note.nil?
        begin
          AccountNote.create_for!(account_id: note.account_id, target_account_id: @target_account.id, comment: [text, note.comment].join("\n"))
        rescue Mastodon::Persistence::RecordInvalid
          AccountNote.create_for!(account_id: note.account_id, target_account_id: @target_account.id, comment: note.comment)
        end
      else
        new_note.change_comment!([text, note.comment, "\n", new_note.comment].join("\n"))
      end
    rescue Mastodon::Persistence::RecordInvalid
      nil
    rescue => e
      @deferred_error = e
    end
  end

  def carry_blocks_over!
    @source_account.blocked_by_relationships.where(account_id: Account.local.pluck(:id)).find_each do |block|
      unless skip_block_move?(block)
        BlockService.new.call(block.account, @target_account)
        add_account_note_if_needed!(block.account) { I18n.t('move_handler.carry_blocks_over_text', acct: @source_account.acct) }
      end
    rescue => e
      @deferred_error = e
    end
  end

  def carry_mutes_over!
    NativeMute.each_muted_by_local(@source_account.id) do |mute|
      unless skip_mute_move?(mute)
        MuteService.new.call(mute.account, @target_account, notifications: mute.hide_notifications)
        add_account_note_if_needed!(mute.account) { I18n.t('move_handler.carry_mutes_over_text', acct: @source_account.acct) }
      end
    rescue => e
      @deferred_error = e
    end
  end

  def add_account_note_if_needed!(account, &block)
    return if AccountNote.exists_between?(account.id, @target_account.id)

    text = I18n.with_locale(account.user_locale.presence || I18n.default_locale, &block)
    AccountNote.create_for!(account_id: account.id, target_account_id: @target_account.id, comment: text)
  end

  def skip_mute_move?(mute)
    mute.account.muting?(@target_account) || mute.account.following?(@target_account)
  end

  def skip_block_move?(block)
    block.account.blocking?(@target_account) || block.account.following?(@target_account)
  end
end
