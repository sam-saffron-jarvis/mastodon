# frozen_string_literal: true

class UpdateAccountReachWorker
  include Sidekiq::Worker
  # This job is using `until_executing` rather than `until_executed` on purpose:
  # with `until_executed`, there exists a time window during which the worker
  # would still hold a lock while not looking at new items in
  # `account_reach:id:to_add`, so there would be no guarantee those items would
  # be processed. `until_executing` ensures anything added while the lock is held
  # will be processed by the worker.
  sidekiq_options queue: 'ingress', lock: :until_executing, retry: 5

  def perform(account_reach_filter_id)
    AccountReachFilter.consolidate_pending!(account_reach_filter_id)
  end
end
