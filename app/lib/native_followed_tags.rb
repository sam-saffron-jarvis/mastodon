# frozen_string_literal: true

module NativeFollowedTags
  Queries = NativeFollowedTagQueries
  Relationships = Data.define(:following_map, :featuring_map)
  Result = Data.define(:follows, :relationships)

  module_function

  def load(account_id, limit)
    rows = Qsql.with { |db| Queries::Page.call(db, account_id:, limit:) }
    following = {}
    featuring = {}
    follows = rows.map do |row|
      tag = Tag.instantiate(row.tag_attributes)
      following[tag.id] = true
      featuring[tag.id] = row.featuring
      TagFollow.instantiate(row.follow_attributes).tap { |follow| follow.association(:tag).target = tag }
    end

    Result.new(follows, Relationships.new(following, featuring))
  end
end
