# frozen_string_literal: true

class Admin::Metrics::Measure::InstanceAccountsMeasure < Admin::Metrics::Measure::BaseMeasure
  include Admin::Metrics::Measure::InstanceQueryHelper

  def self.with_params?
    true
  end

  def key
    'instance_accounts'
  end

  def total_in_time_range?
    false
  end

  protected

  def perform_total_query
    instance_total(AdminMetricQueries::AccountsTotal)
  end

  def perform_data_query
    instance_days(AdminMetricQueries::AccountsDaily)
  end
end
