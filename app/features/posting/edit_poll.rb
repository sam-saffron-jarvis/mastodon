# frozen_string_literal: true

module Posting::EditPoll
  Result = Data.define(:changed, :previous_expires_at)
  private_constant :Result

  def self.call(status, input)
    previous = status.preloadable_poll
    previous_expires_at = previous&.expires_at
    if input.present?
      poll = previous || Poll.new(account: status.account, status: status, votes_count: 0)
      changed = input[:options] != poll.options || ActiveModel::Type::Boolean.new.cast(input[:multiple]) != poll.multiple
      poll.options = input[:options]
      poll.hide_totals = input[:hide_totals] || false
      poll.multiple = input[:multiple] || false
      poll.expires_in = input[:expires_in]
      poll.reset_votes! if changed
      poll.account_id ||= status.account_id
      poll.status_id = status.id
      poll.save!
      status.preload_poll(poll)
      status.poll_id = poll.id
    elsif previous
      previous.destroy
      changed = true
      status.preload_poll(nil)
      status.poll_id = nil
    end
    Result.new(changed: !!changed || previous_expires_at != status.preloadable_poll&.expires_at, previous_expires_at:)
  end
end
