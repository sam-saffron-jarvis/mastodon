# frozen_string_literal: true

module Lists::Export
  BATCH_SIZE = 1_000

  def self.csv(account_id)
    CSV.generate do |csv|
      query = Lists::Queries::ExportMembers
      binds = { account_id:, limit: BATCH_SIZE }
      loop do
        rows = ListQueries.db { |db| query.call(db, **binds) }
        rows.each do |row|
          csv << [row.title, "#{row.username}@#{row.domain || Rails.configuration.x.local_domain}"]
        end
        break if rows.size < BATCH_SIZE

        query = Lists::Queries::ExportMembers.variant(:after)
        binds[:list_id] = rows.last.list_id
        binds[:member_id] = rows.last.account_id
      end
    end
  end
end
