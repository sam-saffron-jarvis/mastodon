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

  def report_statuses
    @report_statuses ||= begin
      bounds = year_as_snowflake_range
      Status.read do |db|
        StatusGraphQueries::AccountStatusesInIdRange.call(
          db, account_id: @account.id, since_id: bounds.begin, max_id: bounds.end
        )
      end.map { |row| Status.instantiate(row.to_h.stringify_keys) }
    end
  end

  def year_as_snowflake_range
    (beginning_snowflake_id..ending_snowflake_id)
  end

  private

  def beginning_snowflake_id
    Mastodon::Snowflake.id_at DateTime.new(year).beginning_of_year
  end

  def ending_snowflake_id
    Mastodon::Snowflake.id_at DateTime.new(year).end_of_year
  end
end
