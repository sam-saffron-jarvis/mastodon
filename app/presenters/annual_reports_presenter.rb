# frozen_string_literal: true

class AnnualReportsPresenter
  alias read_attribute_for_serialization send

  attr_reader :annual_reports

  def initialize(annual_reports)
    @annual_reports = annual_reports
  end

  def accounts
    @accounts ||= Qsql.source.with(connection_owner: ApplicationRecord) do |db|
      HomeStatusPage.load_authors(db, @annual_reports.flat_map(&:account_ids).uniq).values
    end
  end

  def statuses
    @statuses ||= begin
      statuses = Status.find_many(@annual_reports.flat_map(&:status_ids).uniq)
      # Reports can be shared years after generation. Do not serialize a
      # formerly public post once it has become unavailable or non-public.
      statuses.select { |status| status.distributable? && StatusPolicy.new(nil, status).show? }
    end
  end

  def self.model_name
    @model_name ||= ActiveModel::Name.new(self)
  end
end
