# frozen_string_literal: true

class AnnualReport::Source
  attr_reader :account, :year

  def initialize(account, year)
    @account = account
    @year = year
  end

  def generate
    raise NotImplementedError
  end

  def eligible?
    true
  end

  protected

  def query(statement, **binds)
    Qsql.source.with(connection_owner: ApplicationRecord) { |db| statement.call(db, account_id: account.id, **binds) }
  end

  def status_query(statement, **binds)
    query(statement, first_id: Mastodon::Snowflake.id_at(year_start), last_id: Mastodon::Snowflake.id_at(year_start.end_of_year), **binds)
  end

  def status_counts
    @status_counts ||= status_query(AnnualReport::Queries::StatusCounts)
  end

  def year_start
    Time.utc(year)
  end
end
