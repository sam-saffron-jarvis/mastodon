# frozen_string_literal: true

module AccountSearch
  module Queries
    extend Qsql::Queries

    fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

    fragment :search_vector, <<~SQL
      setweight(to_tsvector('simple', a.display_name), 'A') ||
      setweight(to_tsvector('simple', a.username), 'B') ||
      setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C')
    SQL

    fragment :rank, <<~SQL
      (greatest(0, coalesce(s.followers_count, 0)) / (greatest(0, coalesce(s.following_count, 0)) + 1.0) +
      log(greatest(0, coalesce(s.followers_count, 0)) + 2) +
      CASE WHEN s.last_status_at IS NULL THEN 0 ELSE exp(-1.0 * ((greatest(0, abs(extract(DAY FROM age(s.last_status_at))) - 30.0)^2) / (2.0 * ((-1.0 * 30^2) / (2.0 * ln(0.3)))))) END) / 3.0 *
      ts_rank_cd(
        {search_vector},
        to_tsquery('simple', :tsquery), 32)
    SQL

    fragment :matching, <<~SQL
      to_tsquery('simple', :tsquery) @@ ( {search_vector})
    SQL

    fragment :eligible, <<~SQL
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      AND a.moved_to_account_id IS NULL
    SQL

    fragment :approved_local, <<~SQL
      AND (a.domain IS NOT NULL OR EXISTS (
        SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved = TRUE AND u.confirmed_at IS NOT NULL
      ))
    SQL

    Indexability = value 'SELECT indexable FROM accounts WHERE id = :id'

    PublicMatches = many <<~SQL
      SELECT {account_json},
             {rank} AS rank
      FROM accounts a
      LEFT JOIN account_stats s ON a.id = s.account_id
      WHERE {matching}
        {eligible}
        {approved_local}
      ORDER BY rank DESC
      LIMIT :limit OFFSET :offset
    SQL

    ViewerMatches = many <<~SQL
      SELECT {account_json},
             {rank} AS rank,
             count(f.id) AS followed
      FROM accounts a
      LEFT OUTER JOIN follows f ON (a.id = f.account_id AND f.target_account_id = :id) OR (a.id = f.target_account_id AND f.account_id = :id)
      LEFT JOIN account_stats s ON a.id = s.account_id
      WHERE {matching}
        {eligible}
        {approved_local}
      GROUP BY a.id, s.id
      ORDER BY followed DESC, rank DESC
      LIMIT :limit OFFSET :offset
    SQL

    # Following-only search keeps its own visibility and ranking rules.
    FollowedMatches = many <<~SQL
      WITH first_degree AS (
        SELECT target_account_id FROM follows WHERE account_id = :id
        UNION ALL SELECT :id
      )
      SELECT {account_json},
             (count(f.id) + 1) * {rank} AS rank
      FROM accounts a
      LEFT OUTER JOIN follows f ON (a.id = f.account_id AND f.target_account_id = :id)
      LEFT JOIN account_stats s ON a.id = s.account_id
      WHERE a.id IN (SELECT * FROM first_degree)
        AND {matching}
        {eligible}
      GROUP BY a.id, s.id
      ORDER BY rank DESC
      LIMIT :limit OFFSET :offset
    SQL
  end
end
