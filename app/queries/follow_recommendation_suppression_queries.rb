# frozen_string_literal: true

# Explicit SQL for follow_recommendation_suppressions.
module FollowRecommendationSuppressionQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, created_at, updated_at'

  Find = one 'SELECT {columns} FROM follow_recommendation_suppressions WHERE id = :id LIMIT 1'

  FindByAccountId = one 'SELECT {columns} FROM follow_recommendation_suppressions WHERE account_id = :account_id LIMIT 1'

  Insert = one <<~SQL
    INSERT INTO follow_recommendation_suppressions (account_id, created_at, updated_at)
    VALUES (:account_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  UpdateAccountId = one <<~SQL
    UPDATE follow_recommendation_suppressions
    SET account_id = :account_id, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM follow_recommendation_suppressions WHERE id = :id'

  DeleteForAccounts = exec <<~SQL
    DELETE FROM follow_recommendation_suppressions WHERE account_id = ANY(:account_ids::bigint[])
  SQL
end
