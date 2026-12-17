# frozen_string_literal: true

module MoveWorkerQueries
  extend Qsql::Queries

  LocalFollows = many <<~SQL
    SELECT f.id, f.account_id, f.target_account_id,
           (a.requested_deletion_at IS NULL AND EXISTS (
             SELECT 1 FROM follows other WHERE other.account_id = f.account_id AND other.target_account_id = :target_id
           )) AS follows_both
    FROM follows f JOIN accounts a ON a.id = f.account_id
    WHERE f.target_account_id = :source_id AND a.domain IS NULL ORDER BY f.id
  SQL

  ReassignFollows = exec <<~SQL
    UPDATE follows SET target_account_id = :target_account_id
    WHERE id = ANY(:ids::bigint[])
  SQL
end
