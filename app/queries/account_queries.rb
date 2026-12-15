# frozen_string_literal: true

# Shared account lookups and record persistence.
module AccountQueries
  extend Qsql::Queries

  fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

  Find = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.id = :id /*local*/ /*not_deleted*/ /*unsuspended*/ LIMIT 1
  SQL
  Find.optional(:local, 'AND a.domain IS NULL')
      .optional(:not_deleted, 'AND a.requested_deletion_at IS NULL')
      .optional(:unsuspended, 'AND a.suspended_at IS NULL')

  FindMany = many <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.id = ANY(:ids::bigint[])
  SQL

  WithUserAndStatForIds = many <<~SQL.squish
    SELECT {account_json}, to_jsonb(u) AS user_attributes, to_jsonb(s) AS stat_attributes
    FROM accounts a
    LEFT JOIN users u ON u.account_id = a.id
    LEFT JOIN account_stats s ON s.account_id = a.id
    WHERE a.id = ANY(:ids::bigint[])
  SQL

  FindByUri = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.uri = :uri LIMIT 1
  SQL

  SharingUri = many <<~SQL
    SELECT {account_json} FROM accounts a WHERE a.uri = :uri ORDER BY a.id
  SQL

  LocalRecipients = many <<~SQL
    SELECT {account_json} FROM accounts a
    WHERE a.domain IS NULL AND (lower(a.username) = ANY(:usernames::text[]) OR a.id = ANY(:ids::bigint[]))
    ORDER BY (lower(a.username) = ANY(:usernames::text[])) DESC, a.id
  SQL

  LocalReplyTarget = value <<~SQL
    SELECT 1 AS one FROM accounts WHERE domain IS NULL AND id = ANY(:ids::bigint[]) LIMIT 1
  SQL

  ExistsByUri = value <<~SQL.squish
    SELECT 1 AS one FROM accounts WHERE uri = :uri LIMIT 1
  SQL

  ExistsByUriExcept = value <<~SQL.squish
    SELECT 1 AS one FROM accounts WHERE uri = :uri AND id <> :id LIMIT 1
  SQL

  ExistsByUsernameAndDomain = value <<~SQL.squish
    SELECT 1 AS one FROM accounts
    WHERE lower(username) = lower(:username) /*domain*/ /*except_id*/ LIMIT 1
  SQL
  ExistsByUsernameAndDomain.optional(:local, domain: 'AND domain IS NULL')
    .optional(:remote, domain: 'AND lower(domain) = lower(:domain)')
    .optional(:except_id, 'AND id <> :id')

  # Account.find_local / find_remote / UniqueUsernameValidator ordering.
  ByUsernameAndDomain = one <<~SQL.squish
    SELECT {account_json} FROM accounts a
    WHERE lower(a.username) = lower(:username) /*domain*/
    ORDER BY a.id ASC LIMIT 1
  SQL
  ByUsernameAndDomain.optional(:local, domain: 'AND a.domain IS NULL')
    .optional(:remote, domain: 'AND lower(a.domain) = lower(:domain)')

  RecentUnverifiedLinkCards = many <<~SQL.squish
    SELECT id, url FROM preview_cards
    WHERE unverified_author_account_id = :account_id
    ORDER BY id DESC LIMIT :limit
  SQL

  ByOwnerEmail = one <<~SQL.squish
    SELECT {account_json} FROM accounts a JOIN users u ON a.id = u.account_id
    WHERE u.email = :email LIMIT 1
  SQL

  Blocking = many <<~SQL.squish
    SELECT {account_json}
    FROM blocks b JOIN accounts a ON a.id = b.target_account_id
    WHERE b.account_id = :account_id ORDER BY b.id DESC
  SQL

  Muting = many <<~SQL.squish
    SELECT {account_json}
    FROM mutes m JOIN accounts a ON a.id = m.target_account_id
    WHERE m.account_id = :account_id ORDER BY m.id DESC
  SQL

  Tags = many <<~SQL.squish
    SELECT t.* FROM tags t JOIN accounts_tags at ON at.tag_id = t.id
    WHERE at.account_id = :account_id
  SQL

  Exists = value 'SELECT 1 AS one FROM accounts WHERE id = :id LIMIT 1'
  DomainPresent = value 'SELECT 1 AS one FROM accounts WHERE lower(domain) = lower(:domain) LIMIT 1'
  Reviewed = many 'SELECT {account_json} FROM accounts a WHERE a.reviewed_at IS NOT NULL'
  Unreviewed = many 'SELECT {account_json} FROM accounts a WHERE a.reviewed_at IS NULL'
  AnyNonInternal = value 'SELECT 1 AS one FROM accounts WHERE id >= 1 LIMIT 1'
  SingleUserOwner = one <<~SQL
    SELECT {account_json} FROM accounts a
    WHERE a.id >= 1 AND a.domain IS NULL AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
    ORDER BY a.id LIMIT 1
  SQL
  DomainHasFeaturePolicy = value <<~SQL
    SELECT 1 AS one FROM accounts
    WHERE lower(domain) = lower(:domain) AND id <> :id AND feature_approval_policy <> 0 LIMIT 1
  SQL
  Count = value 'SELECT count(*) FROM accounts'

  # Account search (Account::Search replacement).
  Search = many <<~SQL.squish
    SELECT {account_json},
           (greatest(0, coalesce(s.followers_count, 0)) / (greatest(0, coalesce(s.following_count, 0)) + 1.0) +
            log(greatest(0, coalesce(s.followers_count, 0)) + 2) +
            CASE WHEN s.last_status_at IS NULL THEN 0 ELSE exp(-1.0 * ((greatest(0, abs(extract(DAY FROM age(s.last_status_at))) - 30.0)^2) / (2.0 * ((-1.0 * 30^2) / (2.0 * ln(0.3)))))) END) / 3.0 *
           ts_rank_cd(
             setweight(to_tsvector('simple', a.display_name), 'A') ||
             setweight(to_tsvector('simple', a.username), 'B') ||
             setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C'),
             to_tsquery('simple', :tsquery), 32) AS rank
    FROM accounts a
    LEFT JOIN account_stats s ON a.id = s.account_id
    WHERE to_tsquery('simple', :tsquery) @@ (
        setweight(to_tsvector('simple', a.display_name), 'A') ||
        setweight(to_tsvector('simple', a.username), 'B') ||
        setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C'))
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      AND a.moved_to_account_id IS NULL
      AND (a.domain IS NOT NULL OR EXISTS (
        SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved = TRUE AND u.confirmed_at IS NOT NULL
      ))
    ORDER BY rank DESC
    LIMIT :limit OFFSET :offset
  SQL

  AdvancedSearch = many <<~SQL.squish
    SELECT {account_json},
           (greatest(0, coalesce(s.followers_count, 0)) / (greatest(0, coalesce(s.following_count, 0)) + 1.0) +
            log(greatest(0, coalesce(s.followers_count, 0)) + 2) +
            CASE WHEN s.last_status_at IS NULL THEN 0 ELSE exp(-1.0 * ((greatest(0, abs(extract(DAY FROM age(s.last_status_at))) - 30.0)^2) / (2.0 * ((-1.0 * 30^2) / (2.0 * ln(0.3)))))) END) / 3.0 *
           ts_rank_cd(
             setweight(to_tsvector('simple', a.display_name), 'A') ||
             setweight(to_tsvector('simple', a.username), 'B') ||
             setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C'),
             to_tsquery('simple', :tsquery), 32) AS rank,
           count(f.id) AS followed
    FROM accounts a
    LEFT OUTER JOIN follows f ON (a.id = f.account_id AND f.target_account_id = :id) OR (a.id = f.target_account_id AND f.account_id = :id)
    LEFT JOIN account_stats s ON a.id = s.account_id
    WHERE to_tsquery('simple', :tsquery) @@ (
        setweight(to_tsvector('simple', a.display_name), 'A') ||
        setweight(to_tsvector('simple', a.username), 'B') ||
        setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C'))
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      AND a.moved_to_account_id IS NULL
      AND (a.domain IS NOT NULL OR EXISTS (
        SELECT 1 FROM users u WHERE u.account_id = a.id AND u.approved = TRUE AND u.confirmed_at IS NOT NULL
      ))
    GROUP BY a.id, s.id
    ORDER BY followed DESC, rank DESC
    LIMIT :limit OFFSET :offset
  SQL

  AdvancedSearchFollowing = many <<~SQL.squish
    WITH first_degree AS (
      SELECT target_account_id FROM follows WHERE account_id = :id
      UNION ALL SELECT :id
    )
    SELECT {account_json},
           (count(f.id) + 1) *
           (greatest(0, coalesce(s.followers_count, 0)) / (greatest(0, coalesce(s.following_count, 0)) + 1.0) +
            log(greatest(0, coalesce(s.followers_count, 0)) + 2) +
            CASE WHEN s.last_status_at IS NULL THEN 0 ELSE exp(-1.0 * ((greatest(0, abs(extract(DAY FROM age(s.last_status_at))) - 30.0)^2) / (2.0 * ((-1.0 * 30^2) / (2.0 * ln(0.3)))))) END) / 3.0 *
           ts_rank_cd(
             setweight(to_tsvector('simple', a.display_name), 'A') ||
             setweight(to_tsvector('simple', a.username), 'B') ||
             setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C'),
             to_tsquery('simple', :tsquery), 32) AS rank
    FROM accounts a
    LEFT OUTER JOIN follows f ON (a.id = f.account_id AND f.target_account_id = :id)
    LEFT JOIN account_stats s ON a.id = s.account_id
    WHERE a.id IN (SELECT * FROM first_degree)
      AND to_tsquery('simple', :tsquery) @@ (
        setweight(to_tsvector('simple', a.display_name), 'A') ||
        setweight(to_tsvector('simple', a.username), 'B') ||
        setweight(to_tsvector('simple', coalesce(a.domain, '')), 'C'))
      AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL
      AND a.moved_to_account_id IS NULL
    GROUP BY a.id, s.id
    ORDER BY rank DESC
    LIMIT :limit OFFSET :offset
  SQL

  Inboxes = column <<~SQL.squish
    SELECT DISTINCT coalesce(nullif(accounts.shared_inbox_url, ''), accounts.inbox_url) AS preferred_inbox_url
    FROM accounts WHERE accounts.protocol = 1
  SQL

  InsertColumns = %w(
    actor_type also_known_as attribution_domains avatar_content_type avatar_description
    avatar_file_name avatar_file_size avatar_remote_url avatar_storage_schema_version
    avatar_updated_at collections_url created_at discoverable display_name domain
    feature_approval_policy featured_collection_url fields followers_url following_url
    header_content_type header_description header_file_name header_file_size
    header_remote_url header_storage_schema_version header_updated_at hide_collections
    id_scheme inbox_url indexable last_webfingered_at locked memorial moved_to_account_id
    note outbox_url protocol public_key requested_deletion_at requested_review_at
    reviewed_at sensitized_at shared_inbox_url show_featured show_media show_media_replies
    silenced_at suspended_at suspension_origin trendable updated_at uri url username
  ).freeze

  UpdateAssignments = (InsertColumns - ['created_at']).map do |column|
    bind = case column
           when 'fields' then ':fields::jsonb'
           when 'also_known_as', 'attribution_domains' then ":#{column}::varchar[]"
           else ":#{column}"
           end
    "#{column} = CASE WHEN '#{column}' = ANY(:changed::text[]) THEN #{bind} ELSE #{column} END"
  end.join(', ').freeze

  # Saving a profile must not restore an earlier suspension, account move,
  # deletion request or other field that this caller did not change.
  UpdateAll = one <<~SQL.squish
    UPDATE accounts SET #{UpdateAssignments}
    WHERE id = :id RETURNING id, updated_at
  SQL

  InsertValues = InsertColumns.map do |column|
    case column
    when 'fields' then ':fields::jsonb'
    when 'also_known_as', 'attribution_domains' then ":#{column}::varchar[]"
    else ":#{column}"
    end
  end.join(', ')

  Insert = one <<~SQL.squish
    INSERT INTO accounts (#{InsertColumns.join(', ')})
    VALUES (#{InsertValues})
    RETURNING id, created_at, updated_at
  SQL

  InsertWithId = one <<~SQL.squish
    INSERT INTO accounts (id, #{InsertColumns.join(', ')})
    VALUES (:id, #{InsertValues})
    RETURNING id, created_at, updated_at
  SQL


  Delete = exec 'DELETE FROM accounts WHERE id = :id'
end
