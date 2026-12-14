# frozen_string_literal: true

# Explicit Status predicates used by ActivityPub::FetchAllRepliesService. The
# plain Status model does not expose the retired ActiveRecord scopes, so these
# named statements preserve the stock kept/remote/cooldown/unsubscribed rules.
module ActivityPubReplyFilterQueries
  extend Qsql::Queries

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
      AND s.local = FALSE
      AND s.uri IS NOT NULL
      AND NOT (s.uri = ANY(:uris::text[]))
      AND (
        EXISTS (
          SELECT 1 FROM follows f
          JOIN accounts fa ON fa.id = f.account_id
          WHERE f.target_account_id = s.account_id AND fa.domain IS NOT NULL
        )
        OR EXISTS (
          SELECT 1 FROM follows f
          WHERE f.target_account_id = s.account_id AND f.created_at >= s.updated_at
        )
        OR NOT EXISTS (
          SELECT 1 FROM follows f WHERE f.target_account_id = s.account_id
        )
      )
    ORDER BY s.id DESC
  SQL

  DoNotUpdateUris = column <<~SQL
    SELECT s.uri FROM statuses s
    WHERE s.uri = ANY(:uris::text[])
      AND s.deleted_at IS NULL
      AND (
        s.local = TRUE
        OR s.uri IS NULL
        OR s.created_at >= :created_cutoff
        OR s.fetched_replies_at >= :fetched_cutoff
      )
  SQL

  TouchFetchedReplies = exec <<~SQL
    UPDATE statuses s
    SET fetched_replies_at = :now, updated_at = :now
    WHERE s.uri = ANY(:uris::text[])
      AND s.deleted_at IS NULL
      AND s.local = FALSE
      AND s.uri IS NOT NULL
      AND s.created_at <= :created_cutoff
      AND (s.fetched_replies_at IS NULL OR s.fetched_replies_at <= :fetched_cutoff)
  SQL
end
