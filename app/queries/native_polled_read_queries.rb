# frozen_string_literal: true

module NativePolledReadQueries
  extend Qsql::Queries

  fragment :unread_eligible, <<~SQL
    SELECT n.id, n.group_key, n.type
    FROM notifications n JOIN accounts a ON a.id = n.from_account_id
    WHERE n.account_id = :account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      AND n.id > COALESCE((SELECT last_read_id FROM markers WHERE user_id = :user_id AND timeline = 'notifications' LIMIT 1), '-9223372036854775808'::bigint)
      AND (:include_filtered::boolean OR NOT n.filtered)
      AND (:from_account_id::bigint IS NULL OR n.from_account_id = :from_account_id)
      AND (:types::varchar[] IS NULL OR n.type = ANY(:types))
  SQL

  Unread = value(<<~SQL)
    WITH eligible AS NOT MATERIALIZED ({unread_eligible})
    SELECT count(*) FROM (SELECT id FROM eligible ORDER BY id LIMIT :limit) page
  SQL

  GroupedUnread = value(<<~SQL)
    WITH RECURSIVE eligible AS NOT MATERIALIZED ({unread_eligible}),
    keys AS NOT MATERIALIZED (
      SELECT id, COALESCE(CASE WHEN :grouped_types::varchar[] IS NULL OR type = ANY(:grouped_types) THEN group_key END,
                          'ungrouped-' || id) AS key
      FROM eligible
    ), page AS (
      (SELECT id, ARRAY[key] AS seen FROM keys ORDER BY id LIMIT 1)
      UNION ALL
      SELECT next.id, array_append(page.seen, next.key)
      FROM page CROSS JOIN LATERAL (
        SELECT id, key FROM keys WHERE id > page.id AND key <> ALL(page.seen) ORDER BY id LIMIT 1
      ) next WHERE cardinality(page.seen) < :limit::integer
    )
    SELECT count(*) FROM page
  SQL

  DefaultGroupedUnread = value(<<~SQL)
    WITH RECURSIVE eligible AS NOT MATERIALIZED (
      SELECT n.id, COALESCE(n.group_key, 'ungrouped-' || n.id) AS key
      FROM notifications n JOIN accounts a ON a.id = n.from_account_id
      WHERE n.account_id = :account_id AND NOT n.filtered
        AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
        AND (:marker::bigint IS NULL OR n.id > :marker)
    ), page AS (
      (SELECT id, ARRAY[key] AS seen FROM eligible ORDER BY id LIMIT 1)
      UNION ALL
      SELECT next.id, array_append(page.seen, next.key)
      FROM page CROSS JOIN LATERAL (
        SELECT id, key FROM eligible WHERE id > page.id AND key <> ALL(page.seen) ORDER BY id LIMIT 1
      ) next WHERE cardinality(page.seen) < :limit::integer
    )
    SELECT count(*) FROM page
  SQL

  # Match the unordered stock target scan, rather than sorting or joining the
  # input IDs. Plan using their actual values as for a literal IN expression.
  # rubocop:disable-next Rails/SquishedSQLHeredocs
  RelationshipTargets = many(<<~SQL).optional(:without_suspended, 'AND suspended_at IS NULL').skip_if_empty(:ids).custom_plan
    SELECT id, domain FROM accounts
    WHERE requested_deletion_at IS NULL AND id = ANY(:ids::bigint[]) /*without_suspended*/
  SQL

  Relationships = many(<<~SQL)
    SELECT a.id, f.id IS NOT NULL AS following, f.show_reblogs, f.notify, f.languages,
           rf.id IS NOT NULL AS followed_by, b.id IS NOT NULL AS blocking, rb.id IS NOT NULL AS blocked_by,
           m.id IS NOT NULL AS muting, m.hide_notifications, m.expires_at,
           q.id IS NOT NULL AS requested, q.show_reblogs AS requested_reblogs, q.notify AS requested_notify,
           q.languages AS requested_languages, rq.id IS NOT NULL AS requested_by,
           p.id IS NOT NULL AS endorsed, n.comment
    FROM accounts a
    LEFT JOIN follows f ON f.account_id = :viewer_id AND f.target_account_id = a.id
    LEFT JOIN follows rf ON rf.account_id = a.id AND rf.target_account_id = :viewer_id
    LEFT JOIN blocks b ON b.account_id = :viewer_id AND b.target_account_id = a.id
    LEFT JOIN blocks rb ON rb.account_id = a.id AND rb.target_account_id = :viewer_id
    LEFT JOIN mutes m ON m.account_id = :viewer_id AND m.target_account_id = a.id
    LEFT JOIN follow_requests q ON q.account_id = :viewer_id AND q.target_account_id = a.id
    LEFT JOIN follow_requests rq ON rq.account_id = a.id AND rq.target_account_id = :viewer_id
    LEFT JOIN account_pins p ON p.account_id = :viewer_id AND p.target_account_id = a.id
    LEFT JOIN account_notes n ON n.account_id = :viewer_id AND n.target_account_id = a.id
    WHERE a.id = ANY(:ids::bigint[])
  SQL

  DomainBlocks = column 'SELECT domain FROM account_domain_blocks WHERE account_id = :viewer_id AND domain = ANY(:domains::varchar[])'

  AccountById = one(<<~SQL)
    SELECT a.id, a.domain, a.requested_deletion_at, u.approved, u.confirmed_at
    FROM accounts a LEFT JOIN LATERAL (
      SELECT approved, confirmed_at FROM users WHERE account_id = a.id ORDER BY id LIMIT 1
    ) u ON a.domain IS NULL
    WHERE a.id = :id
  SQL

  AccountByHandle = one(<<~SQL)
    SELECT id, requested_deletion_at FROM accounts
    WHERE lower(username) = :username AND lower(domain) IS NOT DISTINCT FROM :domain::varchar
    ORDER BY id LIMIT 1
  SQL

  FollowRequests = value(<<~SQL)
    SELECT count(*) FROM (
      SELECT 1 FROM follow_requests r JOIN accounts a ON a.id = r.account_id
      WHERE r.target_account_id = :account_id AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      LIMIT 40
    ) counted
  SQL
end
