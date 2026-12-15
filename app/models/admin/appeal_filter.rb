# frozen_string_literal: true

class Admin::AppealFilter
  KEYS = %i(status).freeze
  STATES = %w(approved pending rejected).freeze

  def initialize(params)
    @params = params.to_h.symbolize_keys
  end

  def results
    Appeal::Collection.new(state: filter_state, newest_first: true)
  end

  def page(number)
    parts = [filter_state].compact
    limit = Kaminari.config.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    total, records = Appeal.read do |db|
      count = AppealQueries::Count.variant(*parts).call(db)
      records = if offset < count
                  rows = AppealQueries::ReviewPage.variant(*parts).call(db, limit:, offset:)
                  Appeal.for_display(db, rows)
                else
                  []
                end
      [count, records]
    end
    Kaminari.paginate_array(records, total_count: total, limit:, offset:)
  end

  private

  def filter_state
    filters = @params.except(:page)
    unknown = filters.keys - KEYS
    raise Mastodon::InvalidParameterError, "Unknown filter: #{unknown.first}" if unknown.any?

    status = filters[:status].presence&.to_s&.strip
    raise Mastodon::InvalidParameterError, "Unknown status: #{status}" if status && !STATES.include?(status)

    status&.to_sym
  end
end
