# frozen_string_literal: true

# Explicit SQL for follow_recommendation_suppressions.
module FollowRecommendationSuppressionQueries
  extend Qsql::Queries

  fragment :columns, 'id, account_id, created_at, updated_at'

  Find = one 'SELECT {columns} FROM follow_recommendation_suppressions WHERE id = :id LIMIT 1'

  FindByAccountId = one 'SELECT {columns} FROM follow_recommendation_suppressions WHERE account_id = :account_id LIMIT 1'

  ExistsByAccountId = value 'SELECT 1 AS present FROM follow_recommendation_suppressions WHERE account_id = :account_id LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM follow_recommendation_suppressions'

  Rows = many <<~SQL
    SELECT {columns} FROM follow_recommendation_suppressions
    WHERE (:id::bigint IS NULL OR id = :id::bigint)
      AND (:account_id::bigint IS NULL OR account_id = :account_id::bigint)
      AND (cardinality(:account_ids::bigint[]) = 0 OR account_id = ANY(:account_ids::bigint[]))
    ORDER BY id ASC
  SQL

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

  DeleteWhere = exec <<~SQL
    DELETE FROM follow_recommendation_suppressions
    WHERE (:id::bigint IS NULL OR id = :id::bigint)
      AND (:account_id::bigint IS NULL OR account_id = :account_id::bigint)
      AND (cardinality(:account_ids::bigint[]) = 0 OR account_id = ANY(:account_ids::bigint[]))
  SQL
end
