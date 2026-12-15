# frozen_string_literal: true

# Every statement against accounts. The Account ActiveRecord model is retired;
# AccountQueries is the explicit SQL surface for the table and Account is a
# plain value object.
module AccountQueries
  extend Qsql::Queries

  fragment :account_json, "to_jsonb(a) - 'private_key' AS account_attributes"

  Find = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE a.id = :id LIMIT 1
  SQL

  # Relationship responses need only these two columns. Do not project an
  # entire account as JSON or reuse a generic plan across unrelated ID sets.
  RelationshipTargets = many(<<~SQL).optional(:without_suspended, 'AND suspended_at IS NULL').skip_if_empty(:ids).custom_plan
    SELECT id, domain FROM accounts
    WHERE requested_deletion_at IS NULL AND id = ANY(:ids::bigint[]) /*without_suspended*/
  SQL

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

  FindByUsername = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE lower(a.username) = lower(:username) ORDER BY a.id ASC LIMIT 1
  SQL

  FindByDomain = one <<~SQL.squish
    SELECT {account_json} FROM accounts a WHERE lower(a.domain) = lower(:domain) ORDER BY a.id ASC LIMIT 1
  SQL

  RecentUnverifiedLinkCards = many <<~SQL.squish
    SELECT id, url FROM preview_cards
    WHERE unverified_author_account_id = :account_id
    ORDER BY id DESC LIMIT :limit
  SQL

  ByOwnerEmail = one <<~SQL.squish
    SELECT {account_json} FROM accounts a JOIN users u ON a.id = u.account_id
    WHERE u.email = :email LIMIT 1
  SQL

  # Explicit compatibility collection: every predicate is one of the named
  # fragments below. No dynamic SQL or method_missing relation emulation.
  fragment :collection_source, <<~SQL.squish
    FROM accounts a /*relationship*/
    WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*domain*/ /*domain_null*/ /*not_domain*/ /*uris_not*/ /*uri*/ /*uri_prefix*/
      /*uri_null*/ /*username*/ /*username_lower*/ /*actor_type*/ /*locked*/ /*not_locked*/
      /*suspended*/ /*suspended_null*/ /*requested_deletion*/ /*without_requested_deletion*/ /*without_suspended*/
      /*moved_null*/ /*moved_present*/ /*dormant*/ /*without_internal*/ /*without_instance_actor*/ /*local*/ /*remote*/
      /*discoverable*/ /*not_discoverable*/ /*silenced*/ /*without_silenced*/ /*sensitized*/
      /*without_memorial*/ /*memorial*/ /*indexable*/ /*not_indexable*/ /*show_media*/ /*not_show_media*/
      /*show_featured*/ /*not_show_featured*/ /*hide_collections*/ /*not_hide_collections*/
      /*non_automated*/ /*unapproved*/ /*feature_policy_nonzero*/ /*reviewed_at_null*/ /*reviewed_at_not_null*/
      /*followers_of*/ /*following_of*/ /*blocks_of*/ /*blocked_by_of*/ /*except_id*/ /*except_ids*/
      /*id_lt*/ /*id_gt*/ /*activitypub*/ /*with_account_stat*/ /*domains*/ /*username_prefix*/ /*display_name_prefix*/
      /*user_pending*/ /*user_disabled*/ /*user_email*/ /*user_role*/ /*user_ip*/ /*invited_by*/ /*prunable*/
  SQL
  Collection = many 'SELECT {account_json} {collection_source} /*order*/ /*limit*/ /*offset*/'
  CountCollection = value 'SELECT count(*) {collection_source}'

  {
    followers: 'JOIN follows relationship ON relationship.account_id = a.id AND relationship.target_account_id = :account_id',
    following: 'JOIN follows relationship ON relationship.target_account_id = a.id AND relationship.account_id = :account_id',
    blocking: 'JOIN blocks relationship ON relationship.target_account_id = a.id AND relationship.account_id = :account_id',
    blocked_by: 'JOIN blocks relationship ON relationship.account_id = a.id AND relationship.target_account_id = :account_id',
    muting: 'JOIN mutes relationship ON relationship.target_account_id = a.id AND relationship.account_id = :account_id',
  }.each do |name, join|
    Collection.optional(name, relationship: join, order: 'ORDER BY relationship.id DESC')
    Collection.optional(:"#{name}_unordered", relationship: join)
    CountCollection.optional(:"#{name}_unordered", relationship: join)
  end
  [Collection, CountCollection].each do |query|
    query.optional(:ids, 'AND a.id = ANY(:ids::bigint[])')
      .optional(:id, 'AND a.id = :id')
      .optional(:id_null, 'AND FALSE')
      .optional(:domain, 'AND lower(a.domain) = lower(:domain)')
      .optional(:domain_null, 'AND a.domain IS NULL')
      .optional(:not_domain, 'AND lower(a.domain) <> lower(:except_domain)')
      .optional(:uris_not, 'AND (a.domain IS NULL OR lower(a.domain) <> ALL(:except_domains::text[]))')
      .optional(:uri, 'AND a.uri = :uri')
      .optional(:uri_prefix, "AND (a.uri = :uri_prefix OR starts_with(a.uri, :uri_prefix || '/'))")
      .optional(:uri_null, 'AND a.uri IS NULL')
      .optional(:username, 'AND a.username = :username')
      .optional(:username_lower, 'AND lower(a.username) = ANY(:usernames::text[])')
      .optional(:actor_type, 'AND a.actor_type = :actor_type')
      .optional(:locked, 'AND a.locked = TRUE')
      .optional(:not_locked, 'AND a.locked = FALSE')
      .optional(:suspended, 'AND a.suspended_at IS NOT NULL')
      .optional(:suspended_null, 'AND a.suspended_at IS NULL')
      .optional(:requested_deletion, 'AND a.requested_deletion_at IS NOT NULL')
      .optional(:without_requested_deletion, 'AND a.requested_deletion_at IS NULL')
      .optional(:without_suspended, 'AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL')
      .optional(:moved_null, 'AND a.moved_to_account_id IS NULL')
      .optional(:moved_present, 'AND a.moved_to_account_id IS NOT NULL')
      .optional(:dormant, <<~SQL.squish)
        AND EXISTS (SELECT 1 FROM account_stats s WHERE s.account_id = a.id
                    AND (s.last_status_at IS NULL OR s.last_status_at < :dormant_cutoff))
      SQL
      .optional(:without_internal, 'AND a.id >= 1')
      .optional(:without_instance_actor, 'AND a.id <> -99')
      .optional(:local, 'AND a.domain IS NULL')
      .optional(:remote, 'AND a.domain IS NOT NULL')
      .optional(:discoverable, 'AND a.discoverable = TRUE')
      .optional(:not_discoverable, 'AND (a.discoverable IS NOT TRUE)')
      .optional(:silenced, 'AND a.silenced_at IS NOT NULL')
      .optional(:without_silenced, 'AND a.silenced_at IS NULL')
      .optional(:sensitized, 'AND a.sensitized_at IS NOT NULL')
      .optional(:without_memorial, 'AND a.memorial = FALSE')
      .optional(:memorial, 'AND a.memorial = TRUE')
      .optional(:indexable, 'AND a.indexable = TRUE')
      .optional(:not_indexable, 'AND a.indexable = FALSE')
      .optional(:show_media, 'AND a.show_media = TRUE')
      .optional(:not_show_media, 'AND a.show_media = FALSE')
      .optional(:show_featured, 'AND a.show_featured = TRUE')
      .optional(:not_show_featured, 'AND a.show_featured = FALSE')
      .optional(:hide_collections, 'AND a.hide_collections = TRUE')
      .optional(:not_hide_collections, 'AND a.hide_collections = FALSE')
      .optional(:prunable, <<~SQL.squish)
        AND a.domain IS NOT NULL AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL AND a.silenced_at IS NULL
        AND a.actor_type NOT IN ('Application', 'Service', 'Group')
        AND NOT EXISTS (SELECT 1 FROM mentions m WHERE m.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM favourites f WHERE f.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM statuses s WHERE s.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.target_account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.target_account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM mutes m WHERE m.target_account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM reports r WHERE r.target_account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM follow_requests r WHERE r.account_id = a.id)
        AND NOT EXISTS (SELECT 1 FROM follow_requests r WHERE r.target_account_id = a.id)
      SQL
      .optional(:non_automated, "AND (a.actor_type IS NULL OR a.actor_type NOT IN ('Application', 'Service'))")
      .optional(:unapproved, <<~SQL.squish)
        AND (a.domain IS NOT NULL OR a.id IN (
          SELECT u.account_id FROM users u WHERE u.approved = TRUE AND u.confirmed_at IS NOT NULL
        ))
      SQL
      .optional(:feature_policy_nonzero, 'AND a.feature_approval_policy <> 0')
      .optional(:reviewed_at_null, 'AND a.reviewed_at IS NULL')
      .optional(:reviewed_at_not_null, 'AND a.reviewed_at IS NOT NULL')
      .optional(:followers_of, 'AND a.id IN (SELECT f.account_id FROM follows f WHERE f.target_account_id = :target_account_id)')
      .optional(:following_of, 'AND a.id IN (SELECT f.target_account_id FROM follows f WHERE f.account_id = :account_id)')
      .optional(:blocks_of, 'AND a.id IN (SELECT b.target_account_id FROM blocks b WHERE b.account_id = :account_id)')
      .optional(:blocked_by_of, 'AND a.id IN (SELECT b.account_id FROM blocks b WHERE b.target_account_id = :account_id)')
      .optional(:except_id, 'AND a.id <> :except_id')
      .optional(:except_ids, 'AND a.id <> ALL(:except_ids::bigint[])')
      .optional(:id_lt, 'AND a.id < :max_id')
      .optional(:id_gt, 'AND a.id > :since_id')
      .optional(:activitypub, 'AND a.protocol = 1')
      .optional(:with_account_stat, 'AND EXISTS (SELECT 1 FROM account_stats s WHERE s.account_id = a.id)')
      .optional(:domains, 'AND a.domain = ANY(:domains::varchar[])')
      .optional(:username_prefix, 'AND lower(a.username) LIKE lower(:username_prefix)')
      .optional(:display_name_prefix, 'AND a.display_name ILIKE :display_name_prefix')
      .optional(:user_pending, 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND NOT u.approved)')
      .optional(:user_disabled, 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND u.disabled)')
      .optional(:user_email, 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND u.email ILIKE :user_email)')
      .optional(:user_role, 'AND EXISTS (SELECT 1 FROM users u WHERE u.account_id = a.id AND u.role_id = ANY(:role_ids::bigint[]))')
      .optional(:user_ip, 'AND EXISTS (SELECT 1 FROM users u JOIN user_ips p ON p.user_id = u.id WHERE u.account_id = a.id AND p.ip <<= :ip::inet)')
      .optional(:invited_by, 'AND EXISTS (SELECT 1 FROM users u JOIN invites i ON i.id = u.invite_id WHERE u.account_id = a.id AND i.user_id = :inviter_id)')
  end
  Collection.optional(:recent, order: 'ORDER BY a.id DESC')
    .optional(:by_recent_status, order: 'ORDER BY (SELECT s.last_status_at FROM account_stats s WHERE s.account_id = a.id) DESC NULLS LAST, a.id DESC')
    .optional(:partitioned, order: 'ORDER BY row_number() OVER (PARTITION BY a.domain)')
    .optional(:by_activity, order: <<~SQL.squish)
      ORDER BY COALESCE((SELECT u.current_sign_in_at FROM users u WHERE u.account_id = a.id),
                        (SELECT st.last_status_at FROM account_stats st WHERE st.account_id = a.id),
                        to_timestamp(0)) DESC, a.id DESC
    SQL
    .optional(:by_id_asc, order: 'ORDER BY a.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')

  Followers = many <<~SQL.squish
    SELECT {account_json}
    FROM follows f JOIN accounts a ON a.id = f.account_id
    WHERE f.target_account_id = :account_id /*local*/ /*without_requested_deletion*/ /*without_suspended*/
    ORDER BY f.id DESC
  SQL
  Followers.optional(:local, 'AND a.domain IS NULL')
    .optional(:without_requested_deletion, 'AND a.requested_deletion_at IS NULL')
    .optional(:without_suspended, 'AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL')

  Following = many <<~SQL.squish
    SELECT {account_json}
    FROM follows f JOIN accounts a ON a.id = f.target_account_id
    WHERE f.account_id = :account_id /*local*/ /*without_requested_deletion*/ /*without_suspended*/
    ORDER BY f.id DESC
  SQL
  Following.optional(:local, 'AND a.domain IS NULL')
    .optional(:without_requested_deletion, 'AND a.requested_deletion_at IS NULL')
    .optional(:without_suspended, 'AND a.suspended_at IS NULL AND a.requested_deletion_at IS NULL')

  Blocking = many <<~SQL.squish
    SELECT {account_json}
    FROM blocks b JOIN accounts a ON a.id = b.target_account_id
    WHERE b.account_id = :account_id ORDER BY b.id DESC
  SQL

  BlockedBy = many <<~SQL.squish
    SELECT {account_json}
    FROM blocks b JOIN accounts a ON a.id = b.account_id
    WHERE b.target_account_id = :account_id ORDER BY b.id DESC
  SQL

  Muting = many <<~SQL.squish
    SELECT {account_json}
    FROM mutes m JOIN accounts a ON a.id = m.target_account_id
    WHERE m.account_id = :account_id ORDER BY m.id DESC
  SQL

  CollectionItemsFeaturingAccount = many <<~SQL.squish
    SELECT ci.* FROM collection_items ci WHERE ci.account_id = :account_id ORDER BY ci.id ASC
  SQL

  CuratedCollectionItems = many <<~SQL.squish
    SELECT ci.* FROM collections c JOIN collection_items ci ON ci.collection_id = c.id
    WHERE c.account_id = :account_id /*featured_account*/ ORDER BY ci.id ASC
  SQL
  CuratedCollectionItems.optional(:featured_account, 'AND ci.account_id = :featured_account_id')

  FeaturingCollections = many <<~SQL.squish
    SELECT c.* FROM collection_items ci JOIN collections c ON c.id = ci.collection_id
    WHERE ci.account_id = :account_id ORDER BY c.id ASC
  SQL

  Tags = many <<~SQL.squish
    SELECT t.* FROM tags t JOIN accounts_tags at ON at.tag_id = t.id
    WHERE at.account_id = :account_id
  SQL

  Exists = value <<~SQL.squish
    SELECT 1 AS one FROM accounts a WHERE TRUE /*id*/ /*domain*/ /*uri*/ LIMIT 1
  SQL
  Exists.optional(:id, 'AND a.id = :id')
    .optional(:domain, 'AND lower(a.domain) = lower(:domain)')
    .optional(:uri, 'AND a.uri = :uri')

  Count = value 'SELECT count(*) FROM accounts'
  CountDomain = value 'SELECT count(*) FROM accounts WHERE lower(domain) = lower(:domain)'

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

  UpdateAll = one <<~SQL.squish
    UPDATE accounts SET
      actor_type = :actor_type,
      also_known_as = :also_known_as::varchar[],
      attribution_domains = :attribution_domains::varchar[],
      avatar_content_type = :avatar_content_type,
      avatar_description = :avatar_description,
      avatar_file_name = :avatar_file_name,
      avatar_file_size = :avatar_file_size,
      avatar_remote_url = :avatar_remote_url,
      avatar_storage_schema_version = :avatar_storage_schema_version,
      avatar_updated_at = :avatar_updated_at,
      collections_url = :collections_url,
      discoverable = :discoverable,
      display_name = :display_name,
      domain = :domain,
      feature_approval_policy = :feature_approval_policy,
      featured_collection_url = :featured_collection_url,
      fields = :fields::jsonb,
      followers_url = :followers_url,
      following_url = :following_url,
      header_content_type = :header_content_type,
      header_description = :header_description,
      header_file_name = :header_file_name,
      header_file_size = :header_file_size,
      header_remote_url = :header_remote_url,
      header_storage_schema_version = :header_storage_schema_version,
      header_updated_at = :header_updated_at,
      hide_collections = :hide_collections,
      id_scheme = :id_scheme,
      inbox_url = :inbox_url,
      indexable = :indexable,
      last_webfingered_at = :last_webfingered_at,
      locked = :locked,
      memorial = :memorial,
      moved_to_account_id = :moved_to_account_id,
      note = :note,
      outbox_url = :outbox_url,
      protocol = :protocol,
      public_key = :public_key,
      requested_deletion_at = :requested_deletion_at,
      requested_review_at = :requested_review_at,
      reviewed_at = :reviewed_at,
      sensitized_at = :sensitized_at,
      shared_inbox_url = :shared_inbox_url,
      show_featured = :show_featured,
      show_media = :show_media,
      show_media_replies = :show_media_replies,
      silenced_at = :silenced_at,
      suspended_at = :suspended_at,
      suspension_origin = :suspension_origin,
      trendable = :trendable,
      updated_at = :updated_at,
      uri = :uri,
      url = :url,
      username = :username
    WHERE id = :id
    RETURNING id, updated_at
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
