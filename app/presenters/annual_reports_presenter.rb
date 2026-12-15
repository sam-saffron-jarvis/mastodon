# frozen_string_literal: true

class AnnualReportsPresenter
  alias read_attribute_for_serialization send

  attr_reader :annual_reports

  def initialize(annual_reports)
    @annual_reports = annual_reports
  end

  def accounts
    @accounts ||= begin
      accounts = Account.where(id: @annual_reports.flat_map(&:account_ids)).to_a
      AccountStat.preload_for_accounts(accounts)
    end
  end

  def statuses
    @statuses ||= Status.find_many(@annual_reports.flat_map(&:status_ids))
  end

  def self.model_name
    @model_name ||= ActiveModel::Name.new(self)
  end
end
