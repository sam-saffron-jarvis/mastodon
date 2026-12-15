# frozen_string_literal: true

class GenerateAnnualReportWorker
  include Sidekiq::Worker

  def perform(account_id, year)
    account = Account.find_by(id: account_id)
    return true unless account

    report = AnnualReport.new(account, year)
    report.generate
    AsyncRefresh.new(report.refresh_key).finish!
  end
end
