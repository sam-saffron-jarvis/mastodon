# frozen_string_literal: true

# Remote profiles considered by tootctl's media pruning. The age limits are
# part of the query, and batches hold full records because Account#save! must
# keep unrelated profile fields when persisting removal of an avatar or header.
class MediaMaintenance::ProfileCandidates
  def initialize(before)
    @before = before.getutc.floor(6)
  end

  def self.follows?(account)
    MediaAttachment.read { |db| MediaMaintenance::Queries::ProfileHasFollows.call(db, account_id: account.id) }
  end

  def count
    MediaAttachment.read { |db| MediaMaintenance::Queries::ProfileCount.call(db, before: @before) }
  end

  def each_batch(batch_size: 1000)
    return enum_for(:each_batch, batch_size:) unless block_given?

    after_id = nil
    loop do
      rows = MediaAttachment.read do |db|
        if after_id
          MediaMaintenance::Queries::ProfileBatch.variant(:after).call(db, before: @before, limit: batch_size, after_id: after_id)
        else
          MediaMaintenance::Queries::ProfileBatch.call(db, before: @before, limit: batch_size)
        end
      end
      break if rows.empty?

      after_id = rows.last.id
      yield rows.map { |row| Account.instantiate(row.attributes) }
      break if rows.size < batch_size
    end
  end
end
