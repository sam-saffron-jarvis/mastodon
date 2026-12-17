# frozen_string_literal: true

# StatusTrend is read-only in production; refresh writes through
# RankedTrendQueries. Keep Fabricate(:status_trend) inserting one committed row.
class FabricatedStatusTrend < StatusTrend
  extend Qsql::Queries

  InsertStatusTrend = one <<~SQL
    INSERT INTO status_trends (allowed, language, rank, score, account_id, status_id)
    VALUES (:allowed, :language, :rank, :score, :account_id, :status_id) RETURNING *
  SQL

  def save!
    status.save! if status&.new_record?
    account.save! if account&.new_record?
    row = self.class.write do |db|
      InsertStatusTrend.call(db, allowed: allowed?, language:, rank:, score:, status_id: status.id, account_id: account.id)
    end
    assign_attributes(row.to_h)
    mark_persisted
  end
end

Fabricator(:status_trend, from: FabricatedStatusTrend) do
  status
  account
end
