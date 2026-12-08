# frozen_string_literal: true

module NativeCustomEmojis
  Queries = NativeCustomEmojiQueries

  module_function

  def load
    emojis, categories = Qsql.with do |db|
      db.pipeline { |batch| [batch.call(Queries::Listed), batch.call(Queries::Categories)] }
    end

    categories_by_id = categories.value.to_h { |category| [category.id, CustomEmojiCategory.instantiate(category.to_h.stringify_keys)] }
    emojis.value.map do |row|
      CustomEmoji.instantiate(row.to_h.stringify_keys).tap do |emoji|
        emoji.association(:category).target = categories_by_id[emoji.category_id]
      end
    end
  end
end
