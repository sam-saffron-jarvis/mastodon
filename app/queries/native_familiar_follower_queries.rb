# frozen_string_literal: true

# These declarations are also loaded by qsql without Active Support.
# rubocop:disable-next Rails/SquishedSQLHeredocs
module NativeFamiliarFollowerQueries
  extend Qsql::Queries

  fragment :targets, <<~SQL
    SELECT id, hide_collections FROM accounts
    WHERE requested_deletion_at IS NULL AND suspended_at IS NULL
  SQL

  fragment :outgoing, <<~SQL
    SELECT follows.target_account_id FROM follows
    INNER JOIN accounts ON accounts.id = follows.target_account_id
    WHERE follows.account_id = :viewer_id AND (accounts.hide_collections = FALSE OR accounts.hide_collections IS NULL)
  SQL

  # Keep the stock target predicates: equality for one ID, membership for a batch.
  Target = many('{targets} AND id = :id').custom_plan
  Targets = many('{targets} AND id = ANY(:ids::bigint[])').custom_plan

  TargetFollows = many(<<~SQL).custom_plan
    SELECT follows.* FROM follows
    WHERE follows.target_account_id = :id AND follows.account_id IN ({outgoing})
    ORDER BY follows.id ASC
  SQL

  Follows = many(<<~SQL).custom_plan
    SELECT follows.* FROM follows
    WHERE follows.target_account_id = ANY(:ids::bigint[]) AND follows.account_id IN ({outgoing})
    ORDER BY follows.id ASC
  SQL

  Followers = many(<<~SQL).index_by(:id)
    SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes, to_jsonb(s) AS stat_attributes
    FROM accounts a LEFT JOIN account_stats s ON s.account_id = a.id
    WHERE a.id = ANY(:ids::bigint[])
  SQL
end
