# frozen_string_literal: true

module FederationReplies::FetchPolicy
  INITIAL_WAIT = 5.minutes
  COOLDOWN = 15.minutes

  def self.cutoffs(now = Time.current)
    { created_cutoff: now - INITIAL_WAIT, fetched_cutoff: now - COOLDOWN }
  end

  # A scheduling hint for already visible posts. The worker rechecks eligibility
  # with the guarded writer before it makes any remote request.
  def self.due?(local:, distributable:, created_at:, fetched_replies_at:)
    !local && distributable && created_at <= INITIAL_WAIT.ago &&
      (fetched_replies_at.nil? || fetched_replies_at <= COOLDOWN.ago)
  end

  def self.claim(id, now: Time.current)
    id = Status.cast_id(id)
    return unless id

    Status.write do |db|
      ActivityPubReplyFilterQueries::ClaimRootReplyFetch.call(db, id:, now:, **cutoffs(now))
    end
  end
end
