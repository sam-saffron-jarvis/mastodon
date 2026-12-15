# frozen_string_literal: true

module MoveWorkerQueries
  extend Qsql::Queries

  ReassignFollows = exec <<~SQL
    UPDATE follows SET target_account_id = :target_account_id
    WHERE id = ANY(:ids::bigint[])
  SQL
end
