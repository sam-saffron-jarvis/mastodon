# frozen_string_literal: true

class Admin::Metrics::Measure::InstanceStatusesMeasure < Admin::Metrics::Measure::BaseMeasure
  include Admin::Metrics::Measure::InstanceQueryHelper

  def self.with_params?
    true
  end

  def key
    'instance_statuses'
  end

  def total_in_time_range?
    false
  end

  protected

  def perform_total_query
    instance_total(AdminMetricQueries::StatusesTotal)
  end

  def perform_data_query
    return [] unless @start_at && @end_at

    instance_days(AdminMetricQueries::StatusesDaily, earliest_status_id:, latest_status_id:)
  end
end
