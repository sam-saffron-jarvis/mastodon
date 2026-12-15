# frozen_string_literal: true

class Trends::TagFilter
  KEYS = %i(trending status).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def results
    filters = {}
    params.each do |key, value|
      next if key.to_s == 'page' || value.blank?
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}" unless KEYS.include?(key.to_s.to_sym)

      filters[key.to_s] = value.to_s.strip
    end
    review_status = filters['status']
    if review_status && !%w(approved rejected pending_review).include?(review_status)
      raise Mastodon::InvalidParameterError, "Unknown status: #{review_status}"
    end

    binds = { allowed_only: filters['trending'] == 'allowed', review_status: review_status, trendable_by_default: Setting.trendable_by_default }

    Trends::ReviewResults.new(Tag, page_query: RankedTrendQueries::PageTagReview, count_query: RankedTrendQueries::CountTagReview, binds: binds) do |row|
      tag = Tag.instantiate(row.to_h.except(:trend_data))
      tag.preload_trend(TagTrend.instantiate(row.trend_data))
      tag
    end
  end
end
