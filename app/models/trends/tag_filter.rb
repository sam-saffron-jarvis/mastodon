# frozen_string_literal: true

class Trends::TagFilter
  KEYS = %i(trending status).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def review_count
    binds = review_binds
    Tag.read { |db| RankedTrendQueries::CountTagReview.call(db, **binds) }
  end

  def review_page(number)
    binds = review_binds
    limit = Tag.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    rows, total = Tag.read do |db|
      count = RankedTrendQueries::CountTagReview.call(db, **binds)
      page = offset < count ? RankedTrendQueries::PageTagReview.call(db, **binds, limit:, offset:) : []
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
    review_status = filters['status']
    if review_status && !%w(approved rejected pending_review).include?(review_status)
      raise Mastodon::InvalidParameterError, "Unknown status: #{review_status}"
    end

    { allowed_only: filters['trending'] == 'allowed', review_status: review_status, trendable_by_default: Setting.trendable_by_default }
  end

  def hydrate(row)
    tag = Tag.instantiate(row.to_h.except(:trend_data))
    tag.preload_trend(TagTrend.instantiate(row.trend_data))
    tag
  end
end
