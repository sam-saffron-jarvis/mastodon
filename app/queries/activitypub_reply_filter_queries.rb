# frozen_string_literal: true

module ActivityPubReplyFilterQueries
  extend Qsql::Queries

  REMOTE = 's.local IS FALSE AND s.uri IS NOT NULL'
  ELIGIBLE = <<~SQL.squish.freeze
    #{REMOTE} AND s.visibility IN (0, 1)
    AND s.created_at <= :created_cutoff
    AND (s.fetched_replies_at IS NULL OR s.fetched_replies_at <= :fetched_cutoff)
  SQL
  UNSUBSCRIBED = <<~SQL.squish.freeze
    #{REMOTE} AND NOT EXISTS (
      SELECT 1 FROM follows f
      JOIN accounts follower ON follower.id = f.account_id
      WHERE f.target_account_id = s.account_id AND follower.domain IS NULL
        AND f.created_at < s.updated_at
    )
  SQL

  StoredParentForUris = one <<~SQL
    SELECT id FROM statuses
    WHERE deleted_at IS NULL AND uri = ANY(:uris::text[])
    ORDER BY id DESC LIMIT 1
  SQL

  RemoteStatusByUri = one <<~SQL
    SELECT * FROM statuses s
    WHERE s.uri = :uri AND s.local = FALSE AND s.deleted_at IS NULL
    ORDER BY s.id DESC LIMIT 1
  SQL

  UnsubscribedReplyUris = column <<~SQL
    SELECT s.uri FROM statuses s
    WHERE s.in_reply_to_id = :parent_id
      AND s.deleted_at IS NULL
      AND NOT (s.uri = ANY(:uris::text[]))
      AND (#{UNSUBSCRIBED})
    ORDER BY s.id DESC LIMIT :limit
  SQL

  DoNotUpdateUris = column <<~SQL
    SELECT s.uri FROM statuses s
    WHERE s.uri = ANY(:uris::text[])
      AND s.deleted_at IS NULL
      AND NOT (#{ELIGIBLE})
  SQL

  TouchFetchedReplies = exec <<~SQL
    UPDATE statuses s SET fetched_replies_at = :now
    WHERE s.uri = ANY(:uris::text[]) AND s.deleted_at IS NULL AND (#{ELIGIBLE})
  SQL

  ClaimRootReplyFetch = value <<~SQL
    UPDATE statuses s SET fetched_replies_at = :now
    WHERE s.id = :id AND s.deleted_at IS NULL AND (#{ELIGIBLE})
    RETURNING s.uri
  SQL
end
