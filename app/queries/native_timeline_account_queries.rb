# frozen_string_literal: true

module NativeTimelineAccountQueries
  extend Qsql::Queries

  fragment :profile_columns, <<~SQL
    a.id, a.username, a.domain, a.display_name, a.note, a.fields,
           a.uri, a.url, a.id_scheme, a.actor_type, a.created_at, a.updated_at,
           a.locked, a.discoverable, a.indexable, a.hide_collections,
           a.show_media, a.show_media_replies, a.show_featured, a.memorial,
           a.requested_deletion_at, a.suspended_at, a.silenced_at, a.sensitized_at,
           a.feature_approval_policy, a.moved_to_account_id,
           a.avatar_file_name, a.avatar_content_type, a.avatar_description, a.avatar_storage_schema_version,
           a.header_file_name, a.header_content_type, a.header_description, a.header_storage_schema_version,
           GREATEST(stats.followers_count, 0) AS followers_count,
           GREATEST(stats.following_count, 0) AS following_count,
           GREATEST(stats.statuses_count, 0) AS statuses_count,
           stats.last_status_at, u.id AS user_id, u.settings AS user_settings,
           u.approved AS user_approved, u.confirmed_at AS user_confirmed_at,
           role.id AS role_id, role.name AS role_name, role.color AS role_color,
           role.highlighted AS role_highlighted, role.permissions AS role_permissions,
           COALESCE(everyone.permissions, 0) AS everyone_permissions,
           outgoing.account_id IS NOT NULL AS followed_by_viewer,
           incoming.account_id IS NOT NULL AS follows_viewer
  SQL

  fragment :profile_joins, <<~SQL
    LEFT JOIN account_stats stats ON stats.account_id = a.id
    LEFT JOIN LATERAL (
      SELECT id, role_id, settings, approved, confirmed_at FROM users WHERE account_id = a.id ORDER BY id LIMIT 1
    ) u ON a.domain IS NULL
    LEFT JOIN user_roles everyone ON everyone.id = -99 AND u.id IS NOT NULL
    LEFT JOIN user_roles role ON role.id = COALESCE(u.role_id, everyone.id)
    LEFT JOIN follows outgoing ON outgoing.account_id = :viewer_id AND outgoing.target_account_id = a.id
    LEFT JOIN follows incoming ON incoming.account_id = a.id AND incoming.target_account_id = :viewer_id
  SQL

  ById = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT {profile_columns}

    FROM accounts a
    {profile_joins}

    WHERE a.id = ANY(:ids)
  SQL

  # A single account show needs only one profile and two scalar settings.
  SingleProfile = one(<<~SQL)
    SELECT {profile_columns},
           (SELECT jsonb_object_agg(var, value) FROM settings
            WHERE var = 'noindex' OR (:include_email_subscriptions::boolean AND var = 'email_subscriptions')) AS profile_settings
    FROM accounts a
    {profile_joins}
    WHERE a.id = :id
  SQL

  # Select visible requests before limiting, then project their accounts in
  # one statement snapshot. Only the request ID participates in pagination.
  FollowRequests = many(<<~SQL)
    WITH page AS (
      SELECT r.id, r.account_id
      FROM follow_requests r JOIN accounts a ON a.id = r.account_id
      WHERE r.target_account_id = :viewer_id
        AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      ORDER BY r.id DESC LIMIT :limit
    )
    SELECT page.id AS request_id,
           EXISTS (SELECT 1 FROM users other WHERE other.account_id = a.id AND other.id <> u.id) AS multiple_users,
           {profile_columns}

    FROM page JOIN accounts a ON a.id = page.account_id
    {profile_joins}

    ORDER BY page.id DESC
  SQL

  # The input is the stock, already-ranked page. Excluding any row here is
  # an admission signal for the whole page, not a recommendation filter.
  SuggestionProfiles = many(<<~SQL).index_by(:id).skip_if_empty(:ids)
    SELECT {profile_columns}
    FROM accounts a
    {profile_joins}
    WHERE a.id = ANY(:ids) AND a.domain IS NULL
      AND NOT EXISTS (SELECT 1 FROM users other WHERE other.account_id = a.id AND other.id <> u.id)
  SQL

  ByHandle = many(<<~SQL).skip_if_empty(:usernames)
    SELECT a.id, a.username, a.domain, a.url, a.uri, a.id_scheme,
           request.username AS lookup_username, request.domain AS lookup_domain
    FROM unnest(:usernames::text[], :domains::text[]) AS request(username, domain)
    JOIN accounts a ON lower(a.username) = request.username
      AND COALESCE(lower(a.domain), '') = COALESCE(request.domain, '')
  SQL

  Emojis = many(<<~SQL).skip_if_empty(:shortcodes)
    SELECT DISTINCT ON (e.shortcode, e.domain)
           e.id, e.shortcode, e.domain, e.image_file_name, e.image_storage_schema_version, e.visible_in_picker
    FROM unnest(:shortcodes::text[], :domains::text[]) AS request(shortcode, domain)
    JOIN custom_emojis e ON e.shortcode = request.shortcode AND e.domain IS NOT DISTINCT FROM request.domain
    WHERE NOT e.disabled
    ORDER BY e.shortcode, e.domain, e.id DESC
  SQL

  Settings = many(<<~SQL).index_by(:var).skip_if_empty(:keys)
    SELECT var, value FROM settings WHERE var = ANY(:keys)
  SQL
end
