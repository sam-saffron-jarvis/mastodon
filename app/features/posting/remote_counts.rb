# frozen_string_literal: true

module Posting::RemoteCounts
  # Omitted observations leave the existing value intact, while local counts
  # remain authoritative and are never overwritten by a federated payload.
  def self.call(status, likes:, shares:)
    max = StatusStat::MAX_UNTRUSTED_COUNT
    likes = StatusStat::I.cast(likes)&.clamp(0, max)
    shares = StatusStat::I.cast(shares)&.clamp(0, max)
    return if likes.nil? && shares.nil?

    row = Status.write do |db|
      Posting::Queries::SetRemoteStatusCounts.call(db, status_id: status.id, likes:, shares:)
    end
    status.preload_status_stat(StatusStat.instantiate(row.to_h).preload_status(status))
  end
end
