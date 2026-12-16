# frozen_string_literal: true

module FeedMaintenance::Queries
  extend Qsql::Queries

  # Redis needs only the entry ID and the original ID for boost tracking.
  ByAuthor = many(<<~SQL).skip_if_empty(:ids)
    SELECT id, reblog_of_id FROM statuses
    WHERE id = ANY(:ids::bigint[]) AND account_id = :account_id AND deleted_at IS NULL
  SQL

  InvolvingAccount = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.id, s.reblog_of_id FROM statuses s
    WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL AND (
      s.account_id = :account_id OR
      EXISTS (SELECT 1 FROM statuses original WHERE original.id = s.reblog_of_id
              AND original.account_id = :account_id AND original.deleted_at IS NULL) OR
      EXISTS (SELECT 1 FROM mentions m WHERE m.status_id IN (s.id, s.reblog_of_id)
              AND m.account_id = :account_id AND NOT m.silent)
    )
    ORDER BY s.id DESC
  SQL

  # Revoke the last source of an existing feed entry, not just posts that
  # would qualify for insertion today. The author or another tag can keep it.
  OnlyFromTag = many(<<~SQL).skip_if_empty(:ids)
    SELECT s.id, s.reblog_of_id FROM statuses s
    JOIN statuses_tags st ON st.status_id = s.id AND st.tag_id = :tag_id
    WHERE s.id = ANY(:ids::bigint[]) AND s.deleted_at IS NULL AND s.account_id <> :viewer_id
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.account_id = :viewer_id AND f.target_account_id = s.account_id)
      AND NOT EXISTS (
        SELECT 1 FROM statuses_tags other JOIN tag_follows tf ON tf.tag_id = other.tag_id
        WHERE other.status_id = s.id AND tf.account_id = :viewer_id
      )
    ORDER BY s.id
  SQL

  fragment :active_account, <<~SQL
    FROM accounts a JOIN users u ON u.account_id = a.id
    WHERE u.confirmed_at IS NOT NULL AND u.current_sign_in_at >= :cutoff
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
  SQL

  ActiveCount = value 'SELECT COUNT(*) {active_account}'

  ActivePage = many <<~SQL
    SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes {active_account}
    /*after*/ ORDER BY a.id LIMIT :limit
  SQL
  ActivePage.optional(:after, 'AND a.id > :after_id')

  KnownHomeFeedIds = column <<~SQL
    SELECT account_id FROM users
    WHERE account_id = ANY(:ids::bigint[]) AND confirmed_at IS NOT NULL AND current_sign_in_at >= :cutoff
  SQL
end
