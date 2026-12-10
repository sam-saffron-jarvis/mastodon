# frozen_string_literal: true

module NativeTagShow
  Relationships = Data.define(:following_map, :featuring_map)
  Result = Data.define(:tag, :relationships)

  class TagData < ActiveModelSerializers::Model
    attributes :id, :name, :display_name

    def to_param = name

    def history = Trends::History.new('tags', id)
  end
  private_constant :TagData

  module_function

  def direct_connection?
    HomeTimelineDatabase.status_creation_reader_available?(Tag) && !Tag.current_scope && !Tag.global_current_scope && !Tag.default_scopes?
  end

  def load(input, account_id, direct: false)
    name = direct ? HashtagNormalizer.new.normalize(input) : Tag.normalize_value_for(:name, input)
    if direct
      result = HomeTimelineDatabase.read_status_creation(Tag) { |db| [NativeTagShowQueries::ByName.call(db, name:, account_id:)] }
      return unless result

      row = result.first
    else
      row = Qsql.with { |db| NativeTagShowQueries::ByName.call(db, name:, account_id:) }
    end

    tag = if direct
            direct_tag(row, name, input)
          else
            row ? Tag.instantiate(row.attributes) : Tag.new(name: input, display_name: input)
          end
    if account_id
      relationships = Relationships.new({ tag.id => row&.following }, { tag.id => row&.featuring })
    end
    Result.new(tag, relationships)
  end

  def direct_tag(row, name, input)
    return TagData.new(name:, display_name: input) unless row

    stored_name = row.attributes.fetch('name')
    TagData.new(id: row.id, name: stored_name, display_name: row.attributes['display_name'] || stored_name)
  end
  private_class_method :direct_tag
end
