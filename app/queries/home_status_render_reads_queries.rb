# frozen_string_literal: true

module HomeStatusRenderReadsQueries
  extend Qsql::Queries

  # Render only asks whether the viewer and a page account follow in either
  # direction. Resolve every pair this page will inspect in one statement.
  Follows = many(<<~SQL)
    SELECT wanted.account_id, wanted.target_account_id
    FROM unnest(:account_ids::bigint[], :target_account_ids::bigint[]) AS wanted(account_id, target_account_id)
    JOIN follows f ON f.account_id = wanted.account_id AND f.target_account_id = wanted.target_account_id
  SQL
end
