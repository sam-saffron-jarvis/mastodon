# frozen_string_literal: true

module FaspTrendQueries
  extend Qsql::Queries

  ReblogCountSince = value <<~SQL
    SELECT COUNT(*) FROM statuses
    WHERE reblog_of_id = :status_id AND deleted_at IS NULL AND created_at >= :since
  SQL

  ReplyCountSince = value <<~SQL
    SELECT COUNT(*) FROM statuses
    WHERE in_reply_to_id = :status_id AND deleted_at IS NULL AND created_at >= :since
  SQL
end
