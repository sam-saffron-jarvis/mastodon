# frozen_string_literal: true

module FederationReplies
  module Queries
    extend Qsql::Queries

    Page = many(<<~SQL)
      SELECT s.* FROM statuses s
      WHERE s.in_reply_to_id = :status_id AND s.deleted_at IS NULL
        AND s.visibility IN (0, 1) /*author*/ /*min_id*/
      ORDER BY s.id ASC LIMIT :limit
    SQL
    Page.optional(:self_replies, author: 'AND s.account_id = :account_id')
        .optional(:other_replies, author: <<~SQL.squish)
          AND s.account_id <> :account_id AND EXISTS (
            SELECT 1 FROM accounts a WHERE a.id = s.account_id
              AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
          )
        SQL
        .optional(:min_id, 'AND s.id > :min_id')
  end
end
