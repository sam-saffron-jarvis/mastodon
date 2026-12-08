# frozen_string_literal: true

module NativeAccountFeaturedTagQueries
  extend Qsql::Queries

  Owner = one(<<~SQL)
    SELECT jsonb_build_object('id', id, 'username', username, 'domain', domain,
                              'requested_deletion_at', requested_deletion_at, 'suspended_at', suspended_at) AS attributes
    FROM accounts WHERE id = :account_id AND requested_deletion_at IS NULL
  SQL

  # Like account.featured_tags, leave the association's row order unspecified.
  Featured = many(<<~SQL)
    SELECT to_jsonb(f) AS attributes FROM featured_tags f WHERE f.account_id = :account_id
  SQL

  Tags = many(<<~SQL)
    SELECT t.id, to_jsonb(t) AS attributes
    FROM tags t
    WHERE t.id IN (SELECT f.tag_id FROM featured_tags f WHERE f.account_id = :account_id)
  SQL
end
