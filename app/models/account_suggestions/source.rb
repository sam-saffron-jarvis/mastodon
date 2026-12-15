# frozen_string_literal: true

class AccountSuggestions::Source
  DEFAULT_LIMIT = 10
  def get(_account, **kwargs)
    raise NotImplementedError
  end

  protected

  def with_db(&block)
    Account.read(&block)
  end

  def eligible_ids(account, ids:, limit: DEFAULT_LIMIT)
    return [] if ids.empty?

    excluded_ids = excluded_account_ids(account)
    excluded_domains = excluded_domains(account)
    with_db do |db|
      AccountSuggestions::Queries::EligibleIds.call(db, account_id: account.id, excluded_ids:, excluded_domains:, ids:, limit:)
    end
  end

  def excluded_account_ids(account)
    Rails.cache.fetch("exclude_account_ids_for:#{account.id}") do
      with_db { |db| AccountSuggestions::Queries::ExcludedIds.call(db, account_id: account.id) }
    end
  end

  def excluded_domains(account)
    Rails.cache.fetch("exclude_domains_for:#{account.id}") do
      with_db { |db| AccountSuggestions::Queries::ExcludedDomains.call(db, account_id: account.id) }
    end
  end
end
