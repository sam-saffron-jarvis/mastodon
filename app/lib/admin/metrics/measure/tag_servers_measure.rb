# frozen_string_literal: true

class Admin::Metrics::Measure::TagServersMeasure < Admin::Metrics::Measure::BaseMeasure
  def self.with_params?
    true
  end

  def key
    'tag_servers'
  end

  protected

  def perform_total_query
    distinct_remote_servers(@start_at, @end_at)
  end

  def perform_previous_total_query
    distinct_remote_servers(@start_at - length_of_period, @end_at - length_of_period)
  end

  def perform_data_query
    rows = Tag.read do |db|
      AdminMetrics::Queries::TagServersDaily.call(db, tag_id: tag.id, first_id: earliest_status_id, last_id: latest_status_id, start_at: @start_at.to_time, end_at: @end_at.to_time)
    end
    rows.map { |row| { date: row.period, value: row.value.to_s } }
  end

  def distinct_remote_servers(start_at, end_at)
    Tag.read do |db|
      AdminMetrics::Queries::TagServersTotal.call(db, tag_id: tag.id, first_id: snowflake_id(start_at), last_id: snowflake_id(end_at))
    end
  end

  def tag
    @tag ||= Tag.find(params[:id])
  end

  def params
    @params.permit(:id)
  end
end
