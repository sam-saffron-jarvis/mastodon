# frozen_string_literal: true

module AccountRefresh
  STALE_THRESHOLD = 1.day
  BACKGROUND_REFRESH_INTERVAL = 1.week.freeze
  REFRESH_DEADLINE = 6.hours

  module_function

  # A synchronous lookup can refresh sooner than we would schedule a job.
  def stale?(account)
    account.last_webfingered_at.nil? || account.last_webfingered_at <= STALE_THRESHOLD.ago || account.invalidated_username?
  end

  def background_refresh_due?(account)
    return false if account.local?
    return true if account.last_webfingered_at.blank? || account.last_webfingered_at <= BACKGROUND_REFRESH_INTERVAL.ago || account.invalidated_username?
    return false unless account.feature_approval_policy.zero?

    Rails.cache.fetch("feature_approval_policy_availability:#{account.domain}", expires_in: 30.minutes) do
      Account.read { |db| Queries::DomainHasFeaturePolicy.call(db, domain: account.domain, id: account.id) }.present?
    end
  end

  def schedule(account)
    return unless background_refresh_due?(account)

    AccountRefreshWorker.perform_in(rand(REFRESH_DEADLINE), account.id)
  end

  # Signature verification needs the resolved actor back. Unlike a queued
  # refresh this looks up the handle anew rather than passing the loaded actor.
  def refresh_profile(account)
    ResolveAccountService.new.call(account.acct) unless account.local?
  end
end
