# frozen_string_literal: true

class Trends::PreviewCardFilter
  KEYS = %i(trending locale).freeze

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
    binds = { allowed_only: filters['trending'] == 'allowed', language: filters['locale'] }

    Trends::ReviewResults.new(PreviewCard, page_query: RankedTrendQueries::PageLinkReview, count_query: RankedTrendQueries::CountLinkReview, binds: binds) do |row|
      preview_card = PreviewCard.instantiate(row.to_h.except(:trend_data))
      preview_card.preload_trend(PreviewCardTrend.instantiate(row.trend_data))
      preview_card
    end
  end
end
