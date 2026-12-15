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
    !status_query(AnnualReport::Queries::DistributableStatus).nil?
  end

  private

  def most_reblogged_status_id
    status_query(AnnualReport::Queries::MostRebloggedStatus)
  end
end
