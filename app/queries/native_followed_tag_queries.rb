# frozen_string_literal: true

module NativeFollowedTagQueries
  extend Qsql::Queries

  Page = many(<<~SQL.squish)
    SELECT to_jsonb(f) AS follow_attributes, to_jsonb(t) AS tag_attributes,
           EXISTS (SELECT 1 FROM featured_tags ft WHERE ft.tag_id = t.id AND ft.account_id = f.account_id) AS featuring
    FROM tag_follows f
    JOIN tags t ON t.id = f.tag_id
    WHERE f.account_id = :account_id
    ORDER BY f.id DESC
    LIMIT :limit
  SQL
end
