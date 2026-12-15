# frozen_string_literal: true

module NativeCustomEmojiQueries
  extend Qsql::Queries

  fragment :listed, 'e.domain IS NULL AND NOT e.disabled AND e.visible_in_picker'

  # Keep the stock unjoined, unordered scan of listed emojis.
  Listed = many(<<~SQL.squish)
    SELECT "custom_emojis".* FROM "custom_emojis"
    WHERE "custom_emojis"."domain" IS NULL AND "custom_emojis"."disabled" = :disabled
      AND "custom_emojis"."visible_in_picker" = :visible_in_picker
  SQL

  LISTED_FILTERS = { disabled: false, visible_in_picker: true }.freeze

  OwnedActivation = one <<~SQL
    SELECT to_jsonb(s) AS attributes
    FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id = :session_id
    LIMIT 1
  SQL

  TrackingActivation = one <<~SQL
    SELECT to_jsonb(s) AS attributes
    FROM session_activations s
    WHERE s.session_id = :session_id
    LIMIT 1
  SQL

  Categories = many(<<~SQL.squish)
    SELECT c.*
    FROM custom_emoji_categories c
    WHERE c.id IN (SELECT e.category_id FROM custom_emojis e WHERE {listed})
  SQL
end
