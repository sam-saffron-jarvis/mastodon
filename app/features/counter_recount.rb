# frozen_string_literal: true

module CounterRecount
  PAGE_SIZE = 1_000
  Batch = Data.define(:ids) do
    def id = ids.first
  end

  def self.each_account_page(&block)
    each_page(Queries::LocalAccountIds, &block)
  end

  def self.each_status_page(&block)
    each_page(Queries::KeptStatusIds, &block)
  end

  def self.recount_accounts(ids)
    Account.write { |db| Queries::RecountAccounts.call(db, ids:) }
  end

  def self.recount_statuses(ids)
    Status.write { |db| Queries::RecountStatuses.call(db, ids:) }
  end

  def self.each_page(query)
    return enum_for(__method__, query) unless block_given?

    statement = query
    binds = { limit: PAGE_SIZE }
    loop do
      ids = Account.read { |db| statement.call(db, **binds) }
      break if ids.empty?

      yield ids
      break if ids.size < PAGE_SIZE

      statement = query.variant(:after)
      binds[:after_id] = ids.last
    end
  end
  private_class_method :each_page
end
