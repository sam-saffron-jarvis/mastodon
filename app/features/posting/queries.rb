# frozen_string_literal: true

module Posting::Queries
  extend Qsql::Queries

  LockForDiscard = one 'SELECT deleted_at, reblog_of_id FROM statuses WHERE id = :id FOR UPDATE'
  MarkDiscarded = exec 'UPDATE statuses SET deleted_at = :now, updated_at = :now WHERE id = :id'
  CascadeToBoosts = exec <<~SQL
    UPDATE statuses SET deleted_at = :now
    WHERE reblog_of_id = :id AND (deleted_at IS NULL OR deleted_at = :old_deleted_at)
  SQL

  DeleteStatus = exec 'DELETE FROM statuses WHERE id = :id'

  DecrementAuthorStatusCount = one <<~SQL
    UPDATE account_stats SET statuses_count = GREATEST(statuses_count - 1, 0), updated_at = CURRENT_TIMESTAMP
    WHERE account_id = :account_id
    RETURNING *
  SQL

  StoreUri = exec 'UPDATE statuses SET uri = :uri WHERE id = :id'

  HasEditHistory = value 'SELECT EXISTS (SELECT 1 FROM status_edits WHERE status_id = :status_id)'
end
