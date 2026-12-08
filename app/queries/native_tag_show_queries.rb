# frozen_string_literal: true

module NativeTagShowQueries
  extend Qsql::Queries

  ByName = one(<<~SQL)
    SELECT t.id, to_jsonb(t) AS attributes /*viewer*/
    FROM tags t
    WHERE lower(t.name) = lower(:name::text)
    ORDER BY t.id LIMIT 1
  SQL

  ByName.optional(:viewer, <<~SQL)
    , EXISTS (SELECT 1 FROM tag_follows f WHERE f.tag_id = t.id AND f.account_id = :account_id) AS following,
      EXISTS (SELECT 1 FROM featured_tags f WHERE f.tag_id = t.id AND f.account_id = :account_id) AS featuring
  SQL
end
