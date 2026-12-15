# frozen_string_literal: true

class Trends::PreviewCardProviderFilter
  KEYS = [:status].freeze
  STATUSES = { 'approved' => 'trendable', 'rejected' => 'not_trendable', 'pending_review' => 'unreviewed' }.freeze

  def initialize(params)
    @params = params
  end

  def review_count
    status = review_status
    PreviewCardProvider.read { |db| PreviewCardProviderQueries::CountFiltered.call(db, status:) }
  end

  def review_page(number)
    status = review_status
    limit = PreviewCardProvider.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit
    rows, total = PreviewCardProvider.read do |db|
      count = PreviewCardProviderQueries::CountFiltered.call(db, status:)
      page = offset < count ? PreviewCardProviderQueries::Filtered.variant(:page).call(db, status:, limit:, offset:) : []
      [page, count]
    end
    Kaminari.paginate_array(rows.map { |row| PreviewCardProvider.instantiate(row.to_h) }, total_count: total, limit:, offset:)
  end

  private

  def review_status
    status = nil
    @params.each do |key, value|
      next if key.to_s == 'page' || value.blank?
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}" unless key.to_s == 'status'

      status = STATUSES.fetch(value.to_s.strip) { raise Mastodon::InvalidParameterError, "Unknown status: #{value}" }
    end
    status
  end
end
