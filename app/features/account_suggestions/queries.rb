# frozen_string_literal: true

class AccountSuggestions
  module Queries
    extend Qsql::Queries

    ExcludedIds = column(<<~SQL)
      SELECT target_account_id FROM blocks WHERE account_id = :account_id
      UNION ALL
      SELECT account_id FROM blocks WHERE target_account_id = :account_id
      UNION ALL
      SELECT target_account_id FROM mutes WHERE account_id = :account_id
    SQL

    ExcludedDomains = column(<<~SQL)
      SELECT domain FROM account_domain_blocks WHERE account_id = :account_id
    SQL

    fragment :eligible, <<~SQL
      a.id <> :account_id
      AND (a.domain IS NOT NULL OR (u.approved AND u.confirmed_at IS NOT NULL))
      AND a.requested_deletion_at IS NULL AND a.suspended_at IS NULL
      AND a.moved_to_account_id IS NULL AND a.silenced_at IS NULL
      AND a.discoverable AND NOT a.memorial
      AND NOT a.id = ANY(:excluded_ids::bigint[])
      AND (a.domain IS NULL OR NOT a.domain = ANY(:excluded_domains::text[]))
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.target_account_id = a.id AND f.account_id = :account_id)
      AND NOT EXISTS (SELECT 1 FROM follow_requests f WHERE f.target_account_id = a.id AND f.account_id = :account_id)
      AND NOT EXISTS (SELECT 1 FROM follow_recommendation_mutes m WHERE m.target_account_id = a.id AND m.account_id = :account_id)
    SQL

    EligibleIds = column(<<~SQL)
      SELECT a.id
      FROM accounts a LEFT JOIN users u ON u.account_id = a.id
      WHERE {eligible}
        AND a.id = ANY(:ids::bigint[])
      ORDER BY a.id
      LIMIT :limit
    SQL

    Featured = column(<<~SQL)
      SELECT a.id
      FROM accounts a LEFT JOIN users u ON u.account_id = a.id
      JOIN (
        SELECT DISTINCT username, domain FROM unnest(:usernames::text[], :domains::text[]) AS handles(username, domain)
      ) configured ON lower(a.username) = configured.username AND lower(a.domain) IS NOT DISTINCT FROM configured.domain
      WHERE {eligible}
      LIMIT :limit
    SQL

    FriendsOfFriends = many(<<~SQL)
      WITH first_degree AS (
        SELECT f.target_account_id
        FROM follows f JOIN accounts t ON t.id = f.target_account_id
        WHERE f.account_id = :account_id AND NOT t.hide_collections
      )
      SELECT a.id, count(*) AS frequency, s.followers_count
      FROM accounts a
      JOIN follows f ON f.target_account_id = a.id
      JOIN account_stats s ON s.account_id = a.id
      WHERE f.account_id IN (SELECT target_account_id FROM first_degree)
        AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.target_account_id = a.id AND b.account_id = :account_id)
        AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.target_account_id = :account_id AND b.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM mutes m WHERE m.target_account_id = a.id AND m.account_id = :account_id)
        AND (a.domain IS NULL OR NOT EXISTS (SELECT 1 FROM account_domain_blocks b WHERE b.account_id = :account_id AND b.domain = a.domain))
        AND NOT EXISTS (SELECT 1 FROM follows f2 WHERE f2.target_account_id = a.id AND f2.account_id = :account_id)
        AND NOT EXISTS (SELECT 1 FROM follow_requests f2 WHERE f2.target_account_id = a.id AND f2.account_id = :account_id)
        AND NOT EXISTS (SELECT 1 FROM follow_recommendation_mutes m WHERE m.target_account_id = a.id AND m.account_id = :account_id)
        AND a.id <> :account_id AND a.discoverable AND NOT a.memorial
        AND a.suspended_at IS NULL AND a.silenced_at IS NULL AND a.moved_to_account_id IS NULL
      GROUP BY a.id, s.id
      ORDER BY frequency DESC, s.followers_count ASC
      LIMIT :limit
    SQL

    RecentFollows = column(<<~SQL)
      SELECT target_account_id FROM follows WHERE account_id = :account_id ORDER BY id DESC LIMIT 5
    SQL

    Global = many(<<~SQL)
      SELECT a.id, r.reason, CASE WHEN s.language = :locale THEN 1 ELSE 2 END AS locale_order
      FROM global_follow_recommendations r
      JOIN account_summaries s ON s.account_id = r.account_id
      JOIN accounts a ON a.id = r.account_id
      LEFT JOIN users u ON u.account_id = a.id
      WHERE {eligible}
        AND NOT EXISTS (SELECT 1 FROM follow_recommendation_suppressions suppression WHERE suppression.account_id = a.id)
      ORDER BY locale_order ASC, r.rank DESC
      LIMIT :limit
    SQL

    Profiles = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
      SELECT a.id, to_jsonb(a) - 'private_key' AS account_attributes,
             to_jsonb(s) AS stat_attributes, to_jsonb(u) AS user_attributes
      FROM accounts a
      LEFT JOIN account_stats s ON s.account_id = a.id
      LEFT JOIN LATERAL (SELECT * FROM users WHERE account_id = a.id ORDER BY id LIMIT 1) u ON TRUE
      WHERE a.id = ANY(:ids::bigint[])
    SQL
  end
end
