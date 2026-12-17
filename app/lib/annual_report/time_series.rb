# frozen_string_literal: true

class AnnualReport::TimeSeries < AnnualReport::Source
  def generate
    {
      time_series: [
        {
          month: 12,
          statuses: status_counts.total,
          followers: followers_this_year,
        },
      ],
    }
  end

  private

  def followers_this_year
    query(AnnualReport::Queries::FollowerCount, starts_at: year_start, ends_at: year_start.next_year)
  end
end
