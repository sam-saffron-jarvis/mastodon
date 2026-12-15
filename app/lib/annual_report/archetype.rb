# frozen_string_literal: true

class AnnualReport::Archetype < AnnualReport::Source
  # Average number of posts (including replies and reblogs) made by
  # each active user in a single year (2023)
  AVERAGE_PER_YEAR = 113

  def generate
    {
      archetype: archetype,
    }
  end

  private

  def archetype
    counts = status_counts
    if (counts.standalone + counts.replies + counts.reblogs) < AVERAGE_PER_YEAR
      :lurker
    elsif counts.reblogs > (counts.standalone * 2)
      :booster
    elsif counts.polls > (counts.standalone * 0.1) # standalone includes posts with polls
      :pollster
    elsif counts.replies > (counts.standalone * 2)
      :replier
    else
      :oracle
    end
  end
end
