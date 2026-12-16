# frozen_string_literal: true

module NativeTimelineRelationshipQueries
  extend Qsql::Queries

  StatusFlags = tuples <<~SQL
    SELECT 'favourite'::text AS kind, status_id AS id
    FROM favourites WHERE account_id = :viewer_id AND status_id = ANY(:status_ids)
    UNION ALL
    SELECT 'reblog', reblog_of_id
    FROM statuses WHERE account_id = :viewer_id AND reblog_of_id = ANY(:status_ids)
      AND (NOT :kept_boosts_only::boolean OR deleted_at IS NULL)
    UNION ALL
    SELECT 'bookmark', status_id
    FROM bookmarks WHERE account_id = :viewer_id AND status_id = ANY(:status_ids)
    UNION ALL
    SELECT 'mute', conversation_id
    FROM conversation_mutes WHERE account_id = :viewer_id AND conversation_id = ANY(:conversation_ids)
    UNION ALL
    SELECT 'pin', status_id
    FROM status_pins WHERE account_id = :viewer_id AND status_id = ANY(:pinnable_status_ids)
  SQL

  # A create response gets these at separate fields, not as a page-wide map.
  RenderReblogged = value <<~SQL
    SELECT EXISTS (SELECT 1 FROM statuses WHERE account_id = :viewer_id AND reblog_of_id = :status_id AND deleted_at IS NULL)
  SQL
  RenderPinned = value 'SELECT EXISTS (SELECT 1 FROM status_pins WHERE account_id = :viewer_id AND status_id = :status_id)'

  fragment :active_filter, 'custom_filters.account_id = :viewer_id AND (custom_filters.expires_at IS NULL OR custom_filters.expires_at > :now)'

  Filters = many <<~SQL
    SELECT id, phrase, context, expires_at, action
    FROM custom_filters
    WHERE {active_filter}
  SQL
  Filters.index_by(:id)

  # Match the stock reads from the two rule tables. Filters introduced by the
  # keyword scan come first, then any remaining filters from the status scan.
  FilterKeywords = many <<~SQL
    SELECT custom_filter_keywords.custom_filter_id, custom_filter_keywords.keyword, custom_filter_keywords.whole_word
    FROM custom_filter_keywords
    LEFT JOIN custom_filters ON custom_filters.id = custom_filter_keywords.custom_filter_id
    WHERE {active_filter}
  SQL
  FilterKeywords.group_by(:custom_filter_id)

  FilterStatuses = many <<~SQL
    SELECT custom_filter_statuses.custom_filter_id, custom_filter_statuses.status_id
    FROM custom_filter_statuses
    LEFT JOIN custom_filters ON custom_filters.id = custom_filter_statuses.custom_filter_id
    WHERE {active_filter}
  SQL
  FilterStatuses.group_by(:custom_filter_id)

  # Membership only: Account's policy predicates test presence, not the
  # follow preferences or mute expiry stored in the stock relation maps.
  QuoteAuthorFlags = tuples <<~SQL
    SELECT 'following'::text, target_account_id, NULL::text AS domain
    FROM follows WHERE account_id = :viewer_id AND target_account_id = ANY(:author_ids::bigint[])
    UNION ALL
    SELECT 'blocked_by', account_id, NULL
    FROM blocks WHERE target_account_id = :viewer_id AND account_id = ANY(:author_ids::bigint[])
    UNION ALL
    SELECT 'blocking', target_account_id, NULL
    FROM blocks WHERE account_id = :viewer_id AND target_account_id = ANY(:author_ids::bigint[])
    UNION ALL
    SELECT 'muting', target_account_id, NULL
    FROM mutes WHERE account_id = :viewer_id AND target_account_id = ANY(:author_ids::bigint[])
    UNION ALL
    SELECT 'domain_blocking_by_domain', NULL, domain
    FROM account_domain_blocks WHERE account_id = :viewer_id AND domain = ANY(:domains::text[])
  SQL

  QuoteVisibility = many <<~SQL
    WITH preloaded_authors AS (
      SELECT id, domain FROM accounts WHERE id = ANY(:author_ids)
    )
    SELECT quoted.id AS status_id,
           (author.id = -99 OR (author.suspended_at IS NULL AND author.requested_deletion_at IS NULL)) AS author_available,
           preloaded.id IS NOT NULL AS author_preloaded,
           EXISTS (SELECT 1 FROM mentions WHERE status_id = quoted.id AND account_id = :viewer_id) AS mentioned,
           EXISTS (
             SELECT 1 FROM blocks WHERE account_id = author.id AND target_account_id = :viewer_id
           ) AS blocked_by_author,
           EXISTS (
             SELECT 1 FROM account_domain_blocks
             WHERE account_id = author.id AND domain = (SELECT domain FROM accounts WHERE id = :viewer_id)
           ) AS blocked_by_author_domain,
           EXISTS (
             SELECT 1 FROM account_domain_blocks
             WHERE account_id = :viewer_id AND domain = author.domain AND domain IN (SELECT domain FROM preloaded_authors)
           ) AS blocked_domain,
           EXISTS (
             SELECT 1 FROM blocks WHERE account_id = :viewer_id AND target_account_id = preloaded.id
           ) AS blocked_account,
           EXISTS (
             SELECT 1 FROM mutes WHERE account_id = :viewer_id AND target_account_id = preloaded.id
           ) AS muted_account
    FROM statuses AS quoted
    JOIN accounts AS author ON author.id = quoted.account_id
    LEFT JOIN preloaded_authors AS preloaded ON preloaded.id = author.id
    WHERE quoted.id = ANY(:status_ids)
  SQL
  QuoteVisibility.index_by(:status_id).skip_if_empty(:status_ids)
end
