# frozen_string_literal: true

class AnnualReport::TopHashtags < AnnualReport::Source
  MINIMUM_TAGGINGS = 1
  SET_SIZE = 1

  def generate
    {
      top_hashtags: top_hashtags.map do |(name, count)|
                      {
                        name: name,
                        count: count,
                      }
                    end,
    }
  end

  def eligible?
    report_statuses.any? { |status| status.tags.any? }
  end

  private

  def top_hashtags
    counts = Hash.new(0)
    report_statuses.each do |status|
      status.tags.each do |tag|
        name = tag.display_name.presence || tag.name
        counts[name] += 1 if name.present?
      end
    end
    counts.select { |_name, count| count > MINIMUM_TAGGINGS }
          .sort_by { |name, count| [-count, name.to_s] }
          .first(SET_SIZE)
          .to_h
  end
end
