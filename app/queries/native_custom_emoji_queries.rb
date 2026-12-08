# frozen_string_literal: true

module NativeCustomEmojiQueries
  extend Qsql::Queries

  fragment :listed, 'e.domain IS NULL AND NOT e.disabled AND e.visible_in_picker'

  # Keep the stock unjoined, unordered scan of listed emojis.
  Listed = many(<<~SQL.squish)
    SELECT e.* FROM custom_emojis e WHERE {listed}
  SQL

  Categories = many(<<~SQL.squish)
    SELECT c.*
    FROM custom_emoji_categories c
    WHERE c.id IN (SELECT e.category_id FROM custom_emojis e WHERE {listed})
  SQL
end
