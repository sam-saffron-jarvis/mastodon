# frozen_string_literal: true

class Trends::StatusFilter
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

    Trends::ReviewResults.new(Status, page_query: RankedTrendQueries::PageStatusReview, count_query: RankedTrendQueries::CountStatusReview, binds: binds, preloaded: %i(account media_attachments active_mentions)) do |row|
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
end
