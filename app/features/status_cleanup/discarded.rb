# frozen_string_literal: true

module StatusCleanup::Discarded
  BATCH_SIZE = 1_000

  def self.each_expired_batch(cutoff:)
    cutoff = cutoff.to_time.getutc.floor(6)
    query = StatusCleanup::Queries::OldDiscardedStatusIds
    after_id = nil
    loop do
      ids = Status.read do |db|
        if after_id
          query.variant(:after).call(db, cutoff:, after_id:, limit: BATCH_SIZE)
        else
          query.call(db, cutoff:, limit: BATCH_SIZE)
        end
      end
      break if ids.empty?

      after_id = ids.last
      full_batch = ids.size == BATCH_SIZE
      yield ids
      break unless full_batch
    end
  end
end
