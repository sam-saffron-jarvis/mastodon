# frozen_string_literal: true

class Vacuum::FeedsVacuum
  BATCH_SIZE = 1_000

  def perform
    cutoff = User::Activity::ACTIVE_DURATION.ago
    vacuum_feeds!(:home, FeedVacuum::Queries::InactiveHomePage, cutoff)
    vacuum_feeds!(:list, FeedVacuum::Queries::InactiveListPage, cutoff)
  end

  private

  def vacuum_feeds!(type, query, cutoff)
    after_id = nil

    loop do
      rows = Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        if after_id
          query.variant(:after).call(db, cutoff: cutoff, after_id: after_id, limit: BATCH_SIZE)
        else
          query.call(db, cutoff: cutoff, limit: BATCH_SIZE)
        end
      end
      break if rows.empty?

      FeedManager.instance.clean_feeds!(type, rows.map(&:feed_id))
      break if rows.size < BATCH_SIZE

      after_id = rows.last.cursor_id
    end
  end
end
