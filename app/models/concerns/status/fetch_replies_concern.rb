# frozen_string_literal: true

module Status::FetchRepliesConcern
  FETCH_REPLIES_COOLDOWN_MINUTES = 15.minutes
  FETCH_REPLIES_INITIAL_WAIT_MINUTES = 5.minutes

  def should_fetch_replies?
    !local? && distributable? && created_at <= FETCH_REPLIES_INITIAL_WAIT_MINUTES.ago && (
      fetched_replies_at.nil? || fetched_replies_at <= FETCH_REPLIES_COOLDOWN_MINUTES.ago
    )
  end
end
