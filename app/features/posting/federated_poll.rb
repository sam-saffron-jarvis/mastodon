# frozen_string_literal: true

module Posting::FederatedPoll
  Result = Data.define(:changed, :previous_expires_at)
  private_constant :Result

  def self.apply(status, account:, parser:, explicit_edit:)
    previous = status.preloadable_poll
    previous_expires_at = previous&.expires_at
    changed = false

    if parser.valid?
      poll = previous || Poll.new(account:, status:)
      changed = parser.significantly_changes?(poll)
      # Stock accepts tally refreshes without an edit timestamp, but changing
      # the available choices (and resetting votes) requires an explicit edit.
      persist(status, poll, parser, reset_votes: changed) if explicit_edit || !changed
    elsif previous && explicit_edit
      previous.destroy
      status.poll_id = nil
      status.preload_poll(nil)
      changed = true
    end

    Result.new(changed:, previous_expires_at:)
  end

  def self.notify(poll, previous_expires_at:)
    return unless poll&.expires_at && poll.votes_exist?
    # Voters may already have dismissed the notification for an expired poll.
    return if previous_expires_at&.past?

    PollExpirationNotifyWorker.remove_from_scheduled(poll.id) if previous_expires_at && previous_expires_at > poll.expires_at
    PollExpirationNotifyWorker.perform_at(poll.expires_at + 5.minutes, poll.id)
  end

  def self.persist(status, poll, parser, reset_votes:)
    poll.last_fetched_at = Time.now.utc
    poll.options = parser.options
    poll.multiple = parser.multiple
    poll.expires_at = parser.expires_at
    poll.voters_count = parser.voters_count
    poll.cached_tallies = parser.cached_tallies
    poll.reset_votes! if reset_votes
    poll.save!
    status.poll_id = poll.id
    status.preload_poll(poll)
  end
  private_class_method :persist
end
