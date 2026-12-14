# frozen_string_literal: true

class AnnualReport::TopStatuses < AnnualReport::Source
  def generate
    {
      top_statuses: {
        by_reblogs: most_reblogged_status_id&.to_s,
        by_favourites: nil,
        by_replies: nil,
      },
    }
  end

  def eligible?
    report_statuses.any?(&:distributable?)
  end

  private

  def most_reblogged_status_id
    base_scope.max_by { |status| status.status_stat.reblogs_count.to_i }&.id
  end

  def base_scope
    report_statuses.select(&:distributable?).select { |status| status.status_stat.present? }
  end
end
