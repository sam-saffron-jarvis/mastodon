# frozen_string_literal: true

class Trends::StatusFilter
  KEYS = %i(trending locale).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def review_page(number)
    binds = review_binds
    limit = Status.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    rows, total = Status.read do |db|
      count = RankedTrendQueries::CountStatusReview.call(db, **binds)
      page = offset < count ? RankedTrendQueries::PageStatusReview.call(db, **binds, limit:, offset:) : []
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
    attributes = row.to_h.except(:trend_data, :author_data, :stat_data, :media_data, :mention_data, :trend_score)
    status = Status.instantiate(attributes)
    status.preload_trend(StatusTrend.instantiate(row.trend_data))
    status.preload_account(Account.instantiate(row.author_data))
    status.preload_status_stat(StatusStat.instantiate(row.stat_data)) if row.stat_data
    status.preload_media_attachments(Array(row.media_data).map { |media| MediaAttachment.instantiate(media) })
    status.preload_active_mentions(Array(row.mention_data).map { |mention| Mention.instantiate(mention) })
    status
  end
end
