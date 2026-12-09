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
    report_statuses.distributable_visibility.exists?
  end

  private

  def most_reblogged_status_id
    base_scope
      .order(reblogs_count: :desc)
      .pick(:id)
  end

  def base_scope
    report_statuses
      .distributable_visibility
      .joins(:status_stat)
  end
end
