# frozen_string_literal: true

module Posting::PersistPoll
  def self.persist_for_status(db, status, poll)
    return unless poll && (!poll.persisted? || poll.status_id.nil?)

    poll.account_id ||= status.account_id
    poll.status_id = status.id
    poll.save!
    status.poll_id = poll.id
    StatusGraphQueries::UpdateStatusPollId.call(db, id: status.id, poll_id: poll.id) if status.persisted?
  end
end
