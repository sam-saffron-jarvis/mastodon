# frozen_string_literal: true

module Admin::Metrics::Measure::InstanceQueryHelper
  protected

  def params
    @params.permit(:domain, :include_subdomains)
  end

  def instance_filter
    { domain: params[:domain], include_subdomains: ActiveModel::Type::Boolean.new.cast(params[:include_subdomains]) || false }
  end

  def perform_previous_total_query
    nil
  end

  def instance_total(query)
    Account.read { |db| query.call(db, **instance_filter) }
  end

  def instance_days(query, **extra)
    return [] unless @start_at && @end_at

    rows = Account.read do |db|
      query.call(db, start_at: @start_at.to_date, end_at: @end_at.to_date, **instance_filter, **extra)
    end
    rows.map { |row| { date: row.period, value: row.value.to_s } }
  end
end
