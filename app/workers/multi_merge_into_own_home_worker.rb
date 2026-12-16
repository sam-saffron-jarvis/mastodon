# frozen_string_literal: true

class MultiMergeIntoOwnHomeWorker
  include Sidekiq::Worker
  include DatabaseHelper
  include Redisable

  # Jobs for different previous settings must not replace one another. A later
  # commit can enqueue first, and its previous settings need not cover both edits.
  sidekiq_options lock: :until_executing, lock_args_method: ->(args) { args }

  def perform(account_id, old_post_settings, old_reblog_settings)
    with_primary do
      user = User.find_by(account_id:)
      return unless user

      # Read preferences after locking so overlapping jobs (including retries)
      # cannot apply an older view after another job applies a newer one.
      UserSecurity.with_lock(user.id) do
        account = Account.find(account_id)
        account.preload_user(user.reload)
        FeedManager.instance.unmerge_from_own_home(account, old_post_settings, old_reblog_settings)
        FeedManager.instance.merge_into_own_home(account, old_post_settings, old_reblog_settings)
      end
    end
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
