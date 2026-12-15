# frozen_string_literal: true

class Trends::PreviewCardFilter
  KEYS = %i(trending locale).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def review_page(number)
    binds = review_binds
    limit = PreviewCard.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    rows, total = PreviewCard.read do |db|
      count = RankedTrendQueries::CountLinkReview.call(db, **binds)
      page = offset < count ? RankedTrendQueries::PageLinkReview.call(db, **binds, limit:, offset:) : []
      [page, count]
    end
    Kaminari.paginate_array(rows.map { |row| hydrate(row) }, total_count: total, limit:, offset:)
  end

  private

  def review_binds
    filters = {}
    params.each do |key, value|
      next if key.to_s == 'page' || value.blank?
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}" unless KEYS.include?(key.to_s.to_sym)

      filters[key.to_s] = value.to_s.strip
    end
    { allowed_only: filters['trending'] == 'allowed', language: filters['locale'] }
  end

  def hydrate(row)
    preview_card = PreviewCard.instantiate(row.to_h.except(:trend_data))
    preview_card.preload_trend(PreviewCardTrend.instantiate(row.trend_data))
    preview_card
  end
end
