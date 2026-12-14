# frozen_string_literal: true

# Every remaining statement against fasp_follow_recommendations. The
# Fasp::FollowRecommendation ActiveRecord model is retired; this module is the
# only application-level SQL surface for the table.
module FaspFollowRecommendationQueries
  extend Qsql::Queries

  fragment :columns, 'id, requesting_account_id, recommended_account_id, created_at, updated_at'

  Find = one 'SELECT {columns} FROM fasp_follow_recommendations WHERE id = :id LIMIT 1'

  FindPair = one <<~SQL
    SELECT {columns} FROM fasp_follow_recommendations
    WHERE requesting_account_id = :requesting_account_id
      AND recommended_account_id = :recommended_account_id
    LIMIT 1
  SQL

  ForAccountNewest = many <<~SQL
    SELECT {columns} FROM fasp_follow_recommendations
    WHERE requesting_account_id = :account_id
    ORDER BY created_at DESC, id DESC
  SQL

  RecommendedAccountIds = column <<~SQL
    SELECT recommended_account_id FROM fasp_follow_recommendations
    WHERE requesting_account_id = :account_id
    ORDER BY created_at DESC, id DESC
  SQL

  Insert = one <<~SQL
    INSERT INTO fasp_follow_recommendations (requesting_account_id, recommended_account_id, created_at, updated_at)
    VALUES (:requesting_account_id, :recommended_account_id, :created_at, :updated_at)
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM fasp_follow_recommendations WHERE id = :id'

  DeleteOutdated = exec <<~SQL
    DELETE FROM fasp_follow_recommendations WHERE created_at < :cutoff
  SQL

  Count = value 'SELECT COUNT(*) FROM fasp_follow_recommendations'
end
