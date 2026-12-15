# frozen_string_literal: true

class AccountDomainPurgeTargets
  def initialize(filter, **binds)
    @filter = filter
    @binds = binds
  end

  def count
    Account.read { |db| DomainPurgeQueries::AccountCount.variant(@filter).call(db, **@binds) }
  end

  def reorder(order)
    raise ArgumentError, 'Account purge batches order by ID' unless order.nil?

    self
  end

  def find_in_batches(batch_size: 1000)
    return enum_for(:find_in_batches, batch_size: batch_size) unless block_given?

    query = DomainPurgeQueries::AccountBatch.variant(@filter)
    after_id = 0
    loop do
      rows = Account.read { |db| query.call(db, **@binds, limit: batch_size, after_id: after_id) }
      break if rows.empty?

      after_id = rows.last.id
      yield rows.map { |row| Account.instantiate(row.attributes) }
      break if rows.size < batch_size
    end
  end
end
