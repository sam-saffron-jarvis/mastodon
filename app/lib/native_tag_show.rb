# frozen_string_literal: true

module NativeTagShow
  Relationships = Data.define(:following_map, :featuring_map)
  Result = Data.define(:tag, :relationships)

  module_function

  def load(input, account_id)
    name = Tag.normalize_value_for(:name, input)
    lookup = NativeTagShowQueries::ByName
    row = Qsql.with do |db|
      if account_id
        lookup.variant(:viewer).call(db, name:, account_id:)
      else
        lookup.call(db, name:)
      end
    end

    tag = row ? Tag.instantiate(row.attributes) : Tag.new(name: input, display_name: input)
    if account_id
      relationships = Relationships.new({ tag.id => row&.following }, { tag.id => row&.featuring })
    end
    Result.new(tag, relationships)
  end
end
