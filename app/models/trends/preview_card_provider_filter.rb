# frozen_string_literal: true

class Trends::PreviewCardProviderFilter
  KEYS = [:status].freeze
  STATUSES = { 'approved' => 'trendable', 'rejected' => 'not_trendable', 'pending_review' => 'unreviewed' }.freeze

  def initialize(params)
    @params = params
  end

  def results
    status = nil
    @params.each do |key, value|
      next if key.to_s == 'page' || value.blank?
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}" unless key.to_s == 'status'

      status = STATUSES.fetch(value.to_s.strip) { raise Mastodon::InvalidParameterError, "Unknown status: #{value}" }
    end

    Trends::ReviewResults.new(PreviewCardProvider, page_query: PreviewCardProviderQueries::Filtered.variant(:page),
                                                      count_query: PreviewCardProviderQueries::CountFiltered, binds: { status: status }) do |row|
      PreviewCardProvider.instantiate(row.to_h)
    end
  end
end
