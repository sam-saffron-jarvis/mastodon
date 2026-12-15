# frozen_string_literal: true

module NativeCustomEmojis
  Queries = NativeCustomEmojiQueries

  module_function

  def load(direct: false)
    read = lambda do |db|
      db.pipeline { |batch| [batch.call(Queries::Listed, **Queries::LISTED_FILTERS), batch.call(Queries::Categories)] }.map(&:value)
    end
    rows = direct ? HomeTimelineDatabase.read_status_creation(CustomEmoji, &read) : Qsql.with(&read)
    return unless rows

    emojis, categories = rows

    # The API serializer only reads the category's name and featured emoji ID.
    # Reuse the typed query rows instead of building editable category objects.
    categories_by_id = categories.index_by(&:id)
    emojis.map do |row|
      CustomEmoji.instantiate(row.to_h.stringify_keys).tap do |emoji|
        emoji.preload_category(categories_by_id[emoji.category_id])
      end
    end
  end
end
