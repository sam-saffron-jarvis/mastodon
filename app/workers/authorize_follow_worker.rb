# frozen_string_literal: true

class AuthorizeFollowWorker
  include Sidekiq::Worker

  def perform(source_account_id, target_account_id)
    source_account = Account.find(source_account_id)
    target_account = Account.find(target_account_id)

    # Opening an account queues these jobs, but policy may have changed by
    # the time a job runs. Leave requests that no longer qualify pending.
    return unless target_account.local? && !target_account.locked? && !target_account.moved? && !target_account.unavailable?
    return if source_account.unavailable? || source_account.silenced?
    return if target_account.blocking_or_domain_blocking?(source_account) || source_account.blocking?(target_account)

    AuthorizeFollowService.new.call(source_account, target_account, bypass_limit: true)
  rescue Mastodon::Persistence::RecordNotFound
    true
  end
end
