# frozen_string_literal: true

class Vacuum::StatusesVacuum
  include Redisable

  BATCH_SIZE = 1000

  def initialize(retention_period)
    @retention_period = retention_period
  end

  def perform
    vacuum_statuses! if @retention_period.present?
  end

  private

  def vacuum_statuses!
    cutoff_id = retention_period_as_id
    after_id = nil
    query = BatchedRemoveStatusQueries::RemoteStatusesToVacuum
    loop do
      rows = Status.read do |db|
        if after_id
          query.variant(:after).call(db, cutoff_id: cutoff_id, after_id: after_id, limit: BATCH_SIZE)
        else
          query.call(db, cutoff_id: cutoff_id, limit: BATCH_SIZE)
        end
      end
      break if rows.empty?

      statuses = rows.map { |row| Status.instantiate(row.to_h) }
      statuses.each { |status| AccountConversations::RemoveStatus.call(status) }
      ids = statuses.map(&:id)
      if Chewy.enabled?
        remove_from_index(ids, 'chewy:queue:StatusesIndex')
        remove_from_index(ids, 'chewy:queue:PublicStatusesIndex')
      end

      # Foreign keys handle remaining associated records; media files are
      # collected separately by the media vacuum.
      Status.write { |db| BatchedRemoveStatusQueries::DeleteVacuumedStatuses.call(db, ids: ids) }
      break if rows.size < BATCH_SIZE

      after_id = ids.last
    end
  end

  def retention_period_as_id
    Mastodon::Snowflake.id_at(@retention_period.ago, with_random: false)
  end

  def remove_from_index(status_ids, index)
    with_redis { |redis| redis.sadd(index, status_ids) }
  end
end
