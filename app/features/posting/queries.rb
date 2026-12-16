# frozen_string_literal: true

module Posting::Queries
  extend Qsql::Queries

  LockForDiscard = one 'SELECT deleted_at, reblog_of_id FROM statuses WHERE id = :id FOR UPDATE'
  MarkDiscarded = exec 'UPDATE statuses SET deleted_at = :now, updated_at = :now WHERE id = :id'
  CascadeToBoosts = exec <<~SQL
    UPDATE statuses SET deleted_at = :now
    WHERE reblog_of_id = :id AND (deleted_at IS NULL OR deleted_at = :old_deleted_at)
  SQL
end
