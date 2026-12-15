# frozen_string_literal: true

class Admin::Metrics::Measure::OpenedReportsMeasure < Admin::Metrics::Measure::BaseMeasure
  include Admin::Metrics::Measure::QueryHelper

  def key
    'opened_reports'
  end

  protected

  def perform_total_query
    count_in(time_period)
  end

  def perform_previous_total_query
    count_in(previous_time_period)
  end

  def count_in(period)
    start_at = Time.utc(period.begin.year, period.begin.month, period.begin.day)
    end_at = Time.utc(period.end.year, period.end.month, period.end.day)
    Report.read { |db| ReportQueries::OpenedCount.call(db, start_at:, end_at:) }
  end

  def sql_array
    [sql_query_string, { start_at: @start_at, end_at: @end_at }]
  end

  def sql_query_string
    <<~SQL.squish
      SELECT axis.*, (
        WITH new_reports AS (
          SELECT reports.id
          FROM reports
          WHERE date_trunc('day', reports.created_at)::date = axis.period
        )
        SELECT count(*) FROM new_reports
      ) AS value
      FROM (
        #{generated_series_days}
      ) AS axis
    SQL
  end
end
