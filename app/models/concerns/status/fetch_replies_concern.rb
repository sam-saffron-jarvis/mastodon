# frozen_string_literal: true

module Status::FetchRepliesConcern
  extend ActiveSupport::Concern

  FETCH_REPLIES_COOLDOWN_MINUTES = 15.minutes
  FETCH_REPLIES_INITIAL_WAIT_MINUTES = 5.minutes

  class_methods do
    def reply_fetch_cutoffs(now = Time.current)
      { created_cutoff: now - FETCH_REPLIES_INITIAL_WAIT_MINUTES, fetched_cutoff: now - FETCH_REPLIES_COOLDOWN_MINUTES }
    end

    def should_fetch_replies
      scoped(:fetch_replies, **reply_fetch_cutoffs)
    end

    def should_not_fetch_replies
      scoped(:do_not_fetch_replies, **reply_fetch_cutoffs)
    end

    def unsubscribed
      scoped(:unsubscribed)
    end

    def claim_reply_fetch(id, now: Time.current)
      cast = cast_id(id)
      return unless cast

      write do |db|
        ActivityPubReplyFilterQueries::ClaimRootReplyFetch.call(db, id: cast, now: now, **reply_fetch_cutoffs(now))
      end
    end
  end

  def should_fetch_replies?
    !local? && distributable? && created_at <= FETCH_REPLIES_INITIAL_WAIT_MINUTES.ago && (
      fetched_replies_at.nil? || fetched_replies_at <= FETCH_REPLIES_COOLDOWN_MINUTES.ago
    )
  end
end
