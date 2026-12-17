# frozen_string_literal: true

module FeedMaintenance
  module Queries
    extend Qsql::Queries

    # Preserve follow order without materializing account records just to
    # compare the last post time against the feed's oldest score.
    HomeMembers = many <<~SQL
      SELECT f.id AS follow_id, f.target_account_id AS account_id, stats.last_status_at
      FROM follows f JOIN accounts a ON a.id = f.target_account_id
      LEFT JOIN account_stats stats ON stats.account_id = f.target_account_id
      WHERE f.account_id = :account_id AND a.requested_deletion_at IS NULL /*before*/
      ORDER BY f.id DESC LIMIT :limit
    SQL
    HomeMembers.optional(:before, 'AND f.id < :before_id')

    OwnPosts = many <<~SQL
      SELECT id, reblog_of_id FROM statuses
      WHERE account_id = :account_id AND deleted_at IS NULL /*kind*/ /*after*/
      ORDER BY id DESC LIMIT :limit
    SQL
    OwnPosts.optional(:posts, kind: 'AND reblog_of_id IS NULL')
            .optional(:boosts, kind: 'AND reblog_of_id IS NOT NULL')
            .optional(:after, 'AND id > :after_id')

    # Apply the limit before viewer-specific filters. Keep a missing original
    # visible to the policy: it takes a slot but must not enter the feed.
    Candidates = many <<~SQL
      SELECT s.id, s.account_id, s.language, s.in_reply_to_id, s.in_reply_to_account_id,
             s.reply OR s.in_reply_to_id IS NOT NULL AS reply, s.reblog_of_id, original.account_id AS original_author_id
      FROM statuses s LEFT JOIN statuses original ON original.id = s.reblog_of_id AND original.deleted_at IS NULL
      WHERE s.account_id = :account_id AND s.deleted_at IS NULL AND s.visibility IN (0, 1, 2) /*after*/
      ORDER BY s.id DESC LIMIT :limit
    SQL
    Candidates.optional(:after, 'AND s.id > :after_id')

    fragment :excluded, <<~SQL
      EXISTS (SELECT 1 FROM blocks b WHERE b.account_id = :viewer_id AND b.target_account_id = candidate.account_id)
      OR EXISTS (SELECT 1 FROM mutes m WHERE m.account_id = :viewer_id AND m.target_account_id = candidate.account_id)
    SQL

    ExcludedMentions = column <<~SQL
      SELECT DISTINCT candidate.status_id FROM mentions candidate
      WHERE candidate.status_id = ANY(:ids::bigint[]) AND NOT candidate.silent AND ({excluded})
    SQL

    DeliveryRules = many(<<~SQL).index_by(:account_id).skip_if_empty(:ids)
      SELECT candidate.account_id, f.id IS NOT NULL AS following, f.languages, f.show_reblogs IS FALSE AS hide_boosts,
             ({excluded}) AS excluded,
             EXISTS (SELECT 1 FROM blocks b WHERE b.account_id = candidate.account_id AND b.target_account_id = :viewer_id) AS blocked_by,
             EXISTS (SELECT 1 FROM account_domain_blocks d WHERE d.account_id = :viewer_id AND d.domain = a.domain) AS blocked_domain,
             EXISTS (SELECT 1 FROM list_accounts la WHERE la.list_id = :list_id::bigint AND la.account_id = candidate.account_id) AS listed,
             EXISTS (SELECT 1 FROM list_accounts la JOIN lists l ON l.id = la.list_id
                     WHERE l.account_id = :viewer_id AND l.exclusive AND la.account_id = candidate.account_id) AS exclusive
      FROM unnest(:ids::bigint[]) AS candidate(account_id)
      LEFT JOIN accounts a ON a.id = candidate.account_id
      LEFT JOIN follows f ON f.account_id = :viewer_id AND f.target_account_id = candidate.account_id
    SQL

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
end
