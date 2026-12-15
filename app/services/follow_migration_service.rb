# frozen_string_literal: true

class FollowMigrationService < FollowService
  # Follow an account with the same settings as another account, and unfollow the old account once the request is sent
  # @param [Account] source_account From which to follow
  # @param [Account] target_account Account to follow
  # @param [Account] old_target_account Account to unfollow once the follow request has been sent to the new one
  # @option [Boolean] bypass_locked Whether to immediately follow the new account even if it is locked
  def call(source_account, target_account, old_target_account, bypass_locked: false)
    @old_target_account = old_target_account

    @original_follow = source_account.active_relationships.find_by(target_account: old_target_account)
    reblogs          = @original_follow&.show_reblogs?
    notify           = @original_follow&.notify?
    languages        = @original_follow&.languages

    super(source_account, target_account, reblogs: reblogs, notify: notify, languages: languages, bypass_locked: bypass_locked, bypass_limit: true)
  end

  private

  def request_follow!
    source = @source_account
    target = @target_account
    previous_target = @old_target_account
    source_id = source.id
    target_id = target.id
    previous_target_id = previous_target.id
    local = target.local?
    activitypub = target.activitypub?
    inbox_url = target.inbox_url
    options = follow_options.merge(rate_limit: @options[:with_rate_limit], bypass_limit: @options[:bypass_limit])

    ApplicationRecord.transaction do
      request = source.request_follow!(target, **options) do |created|
        if local
          LocalNotificationWorker.perform_async(target_id, created.id, FollowRequests::ACTIVITY_TYPE, 'follow_request')
          UnfollowService.new.call(source, previous_target, skip_unmerge: true)
        elsif activitypub
          ActivityPub::MigratedFollowDeliveryWorker.perform_async(build_json(created), source_id, inbox_url, previous_target_id)
        end
      end
      migrate_list_accounts!
      request
    end
  end

  def change_follow_options!
    migrate_list_accounts!
    super
  end

  def change_follow_request_options!
    migrate_list_accounts!
    super
  end

  def direct_follow!
    follow = super

    migrate_list_accounts!
    UnfollowService.new.call(@source_account, @old_target_account, skip_unmerge: true)

    follow
  end

  def migrate_list_accounts!
    Lists::Membership.lists_for_follow_ids([@original_follow.id]).each do |list|
      list.accounts << @target_account
    rescue Mastodon::Persistence::RecordInvalid
      nil
    end
  end
end
