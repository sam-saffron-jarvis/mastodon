# frozen_string_literal: true

class AnnualReport::TopHashtags < AnnualReport::Source
  MINIMUM_TAGGINGS = 1
  SET_SIZE = 1

  def generate
    { top_hashtags: top_hashtags.map { |row| { name: row.name, count: row.count } } }
  end

  def eligible?
    !status_query(AnnualReport::Queries::TaggedStatus).nil?
  end

  private

  def top_hashtags
    status_query(AnnualReport::Queries::TopHashtags, minimum_taggings: MINIMUM_TAGGINGS, limit: SET_SIZE)
  end
end
