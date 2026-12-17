# frozen_string_literal: true

module Lists::FeedMembers
  BATCH_SIZE = 1_000

  def self.each(list_id)
    return enum_for(__method__, list_id) unless block_given?

    query = Lists::Queries::FeedMembers
    binds = { list_id:, limit: BATCH_SIZE }
    loop do
      rows = ListQueries.db { |db| query.call(db, **binds) }
      rows.each { |row| yield row }
      break if rows.size < BATCH_SIZE

      query = Lists::Queries::FeedMembers.variant(:after)
      binds[:after_id] = rows.last.account_id
    end
  end
end
