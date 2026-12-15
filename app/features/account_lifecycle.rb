# frozen_string_literal: true

module AccountLifecycle
  BATCH_SIZE = 1_000

  class << self
    def remove_status_trends(account_id)
      Account.write { |db| Queries::DeleteStatusTrends.call(db, account_id:) }
    end

    def suspend_unallowed_domain_accounts(domain)
      each_domain_batch(Queries::UnallowedDomainAccountIds, domain) do |rows|
        Account.write do |db|
          Queries::SuspendUnallowedDomainAccounts.call(db, domain:, ids: rows.map(&:id), now: Time.current.floor(6))
        end
      end
    end

    def each_unallowed_domain_account(domain)
      each_domain_batch(Queries::UnallowedDomainAccounts, domain) do |rows|
        rows.each { |row| yield Account.instantiate(row.account_attributes) }
      end
    end

    private

    def each_domain_batch(query, domain)
      binds = { domain:, limit: BATCH_SIZE }
      loop do
        statement = binds.key?(:after_id) ? query.variant(:after) : query
        rows = Account.read { |db| statement.call(db, **binds) }
        break if rows.empty?

        yield rows
        break if rows.size < BATCH_SIZE

        binds[:after_id] = rows.last.id
      end
    end
  end
end
