# frozen_string_literal: true

module FollowRecommendationMuteQueries
  extend Qsql::Queries

  ValidatePair = one <<~SQL.squish
    SELECT EXISTS (SELECT 1 FROM accounts WHERE id = :account_id) AS account_exists,
           EXISTS (SELECT 1 FROM accounts WHERE id = :target_account_id) AS target_exists,
           EXISTS (SELECT 1 FROM follow_recommendation_mutes
                   WHERE account_id = :account_id AND target_account_id = :target_account_id) AS duplicate
  SQL

  Insert = value <<~SQL.squish
    INSERT INTO follow_recommendation_mutes (account_id, target_account_id, created_at, updated_at)
    VALUES (:account_id, :target_account_id, :now, :now)
    RETURNING id
  SQL
end
