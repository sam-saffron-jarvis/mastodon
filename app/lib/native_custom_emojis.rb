# frozen_string_literal: true

module NativeCustomEmojis
  Queries = NativeCustomEmojiQueries

  module_function

  def load
    emojis, categories = Qsql.with do |db|
      db.pipeline { |batch| [batch.call(Queries::Listed), batch.call(Queries::Categories)] }
    end

    # The API serializer only reads the category's name and featured emoji ID.
    # Reuse the typed query rows instead of building editable category objects.
    categories_by_id = categories.value.index_by(&:id)
    emojis.value.map do |row|
      CustomEmoji.instantiate(row.to_h.stringify_keys).tap do |emoji|
        emoji.preload_category(categories_by_id[emoji.category_id])
      end
    end
  end
end
