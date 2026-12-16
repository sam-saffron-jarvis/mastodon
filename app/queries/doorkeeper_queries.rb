# frozen_string_literal: true

# Explicit SQL surface for Doorkeeper's OAuth tables. The three Doorkeeper
# models are plain ActiveModel value objects backed by these named statements;
# no ActiveRecord relation or dynamic SQL builder is involved.
module DoorkeeperQueries
  module ApplicationQueries
    extend Qsql::Queries

    Find = one 'SELECT to_jsonb(a) AS attributes FROM oauth_applications a WHERE a.id = :id LIMIT 1'
    FindByUid = one 'SELECT to_jsonb(a) AS attributes FROM oauth_applications a WHERE a.uid = :uid LIMIT 1'
    WebApp = one 'SELECT to_jsonb(a) AS attributes FROM oauth_applications a WHERE a.superapp ORDER BY a.id LIMIT 1'
    ByCreationTime = many 'SELECT to_jsonb(a) AS attributes FROM oauth_applications a ORDER BY a.created_at, a.id'
    CountOwned = value "SELECT COUNT(*) FROM oauth_applications WHERE owner_type = 'User' AND owner_id = :owner_id"
    OwnedPage = many <<~SQL.squish
      SELECT to_jsonb(a) AS attributes FROM oauth_applications a
      WHERE a.owner_type = 'User' AND a.owner_id = :owner_id
      ORDER BY a.id DESC LIMIT :limit OFFSET :offset
    SQL
    FindOwned = one <<~SQL.squish
      SELECT to_jsonb(a) AS attributes FROM oauth_applications a
      WHERE a.owner_type = 'User' AND a.owner_id = :owner_id AND a.id = :id
    SQL
    CountAll = value 'SELECT COUNT(*) AS count FROM oauth_applications a'
    AuthorizedFor = many <<~SQL.squish
      SELECT to_jsonb(a) AS attributes FROM oauth_applications a
      WHERE EXISTS (
        SELECT 1 FROM oauth_access_tokens t
        WHERE t.application_id = a.id AND t.resource_owner_id = :resource_owner_id AND t.revoked_at IS NULL
      )
      ORDER BY a.id ASC
    SQL
    ExistsUid = value 'SELECT 1 AS one FROM oauth_applications WHERE uid = :uid /*except_id*/ LIMIT 1'
    ExistsUid.optional(:except_id, 'AND id <> :id')
    Insert = one <<~SQL.squish
      INSERT INTO oauth_applications (confidential, created_at, name, owner_id, owner_type, redirect_uri, scopes, secret, superapp, uid, updated_at, website)
      VALUES (:confidential, :created_at, :name, :owner_id, :owner_type, :redirect_uri, :scopes, :secret, :superapp, :uid, :updated_at, :website)
      RETURNING id, created_at, updated_at
    SQL
    InsertWithId = one <<~SQL.squish
      INSERT INTO oauth_applications (id, confidential, created_at, name, owner_id, owner_type, redirect_uri, scopes, secret, superapp, uid, updated_at, website)
      VALUES (:id, :confidential, :created_at, :name, :owner_id, :owner_type, :redirect_uri, :scopes, :secret, :superapp, :uid, :updated_at, :website)
      RETURNING id, created_at, updated_at
    SQL
    UpdateAll = one <<~SQL.squish
      UPDATE oauth_applications SET
        confidential = CASE WHEN 'confidential' = ANY(:changed::text[]) THEN :confidential ELSE confidential END,
        name = CASE WHEN 'name' = ANY(:changed::text[]) THEN :name ELSE name END,
        owner_id = CASE WHEN 'owner_id' = ANY(:changed::text[]) THEN :owner_id ELSE owner_id END,
        owner_type = CASE WHEN 'owner_type' = ANY(:changed::text[]) THEN :owner_type ELSE owner_type END,
        redirect_uri = CASE WHEN 'redirect_uri' = ANY(:changed::text[]) THEN :redirect_uri ELSE redirect_uri END,
        scopes = CASE WHEN 'scopes' = ANY(:changed::text[]) THEN :scopes ELSE scopes END,
        secret = CASE WHEN 'secret' = ANY(:changed::text[]) THEN :secret ELSE secret END,
        superapp = CASE WHEN 'superapp' = ANY(:changed::text[]) THEN :superapp ELSE superapp END,
        uid = CASE WHEN 'uid' = ANY(:changed::text[]) THEN :uid ELSE uid END,
        updated_at = :updated_at,
        website = CASE WHEN 'website' = ANY(:changed::text[]) THEN :website ELSE website END
      WHERE id = :id RETURNING id, updated_at
    SQL
    Delete = exec 'DELETE FROM oauth_applications WHERE id = :id'
  end

  module AccessTokenQueries
    extend Qsql::Queries

    Find = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.id = :id LIMIT 1'
    FindForUpdate = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.id = :id FOR UPDATE'
    FindByToken = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.token = :token LIMIT 1'
    FindByRefreshToken = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.refresh_token = :refresh_token LIMIT 1'
    FirstForOwner = one <<~SQL.squish
      SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t
      WHERE t.application_id = :application_id AND t.resource_owner_id = :resource_owner_id
      ORDER BY t.id LIMIT 1
    SQL
    AuthorizedCandidates = many <<~SQL.squish
      SELECT t.id, to_jsonb(t) AS attributes FROM oauth_access_tokens t
      WHERE t.application_id IS NOT DISTINCT FROM :application_id::bigint AND t.revoked_at IS NULL
        AND (t.resource_owner_id = :resource_owner_id OR (t.resource_owner_id IS NULL AND :resource_owner_id::bigint IS NULL))
        /*unexpired*/ /*after*/
      ORDER BY t.id LIMIT :limit
    SQL
    AuthorizedCandidates.optional(:unexpired, 'AND (t.expires_in IS NULL OR t.created_at + MAKE_INTERVAL(secs => t.expires_in) >= :now)')
      .optional(:after, 'AND t.id > :after_id')
    StreamingIds = many <<~SQL.squish
      SELECT id FROM oauth_access_tokens WHERE application_id = :application_id /*owner*/ /*after*/
      ORDER BY id LIMIT :limit
    SQL
    StreamingIds.optional(:owner, 'AND resource_owner_id = :resource_owner_id').optional(:after, 'AND id > :after_id')
    LastUsedByApplication = many <<~SQL.squish
      SELECT t.application_id AS application_id, MAX(t.last_used_at) AS last_used_at
      FROM oauth_access_tokens t
      WHERE t.resource_owner_id = :resource_owner_id AND t.last_used_at IS NOT NULL
      GROUP BY t.application_id
    SQL
    ExistsToken = value 'SELECT 1 AS one FROM oauth_access_tokens WHERE token = :token /*except_id*/ LIMIT 1'
    ExistsToken.optional(:except_id, 'AND id <> :id')
    ExistsRefresh = value 'SELECT 1 AS one FROM oauth_access_tokens WHERE refresh_token = :refresh_token /*except_id*/ LIMIT 1'
    ExistsRefresh.optional(:except_id, 'AND id <> :id')
    Insert = one <<~SQL.squish
      INSERT INTO oauth_access_tokens (application_id, created_at, expires_in, last_used_at, last_used_ip, refresh_token, resource_owner_id, revoked_at, scopes, token)
      VALUES (:application_id, :created_at, :expires_in, :last_used_at, :last_used_ip::text::inet, :refresh_token, :resource_owner_id, :revoked_at, :scopes, :token)
      RETURNING id, created_at
    SQL
    InsertWithId = one <<~SQL.squish
      INSERT INTO oauth_access_tokens (id, application_id, created_at, expires_in, last_used_at, last_used_ip, refresh_token, resource_owner_id, revoked_at, scopes, token)
      VALUES (:id, :application_id, :created_at, :expires_in, :last_used_at, :last_used_ip::text::inet, :refresh_token, :resource_owner_id, :revoked_at, :scopes, :token)
      RETURNING id, created_at
    SQL
    # Keep concurrent revocations and credential changes when a stale token
    # instance records last use or updates another unrelated attribute.
    UpdateAll = one <<~SQL.squish
      UPDATE oauth_access_tokens SET
        application_id = CASE WHEN 'application_id' = ANY(:changed::text[]) THEN :application_id ELSE application_id END,
        created_at = CASE WHEN 'created_at' = ANY(:changed::text[]) THEN :created_at ELSE created_at END,
        expires_in = CASE WHEN 'expires_in' = ANY(:changed::text[]) THEN :expires_in ELSE expires_in END,
        last_used_at = CASE WHEN 'last_used_at' = ANY(:changed::text[]) THEN :last_used_at ELSE last_used_at END,
        last_used_ip = CASE WHEN 'last_used_ip' = ANY(:changed::text[]) THEN :last_used_ip::text::inet ELSE last_used_ip END,
        refresh_token = CASE WHEN 'refresh_token' = ANY(:changed::text[]) THEN :refresh_token ELSE refresh_token END,
        resource_owner_id = CASE WHEN 'resource_owner_id' = ANY(:changed::text[]) THEN :resource_owner_id ELSE resource_owner_id END,
        revoked_at = CASE WHEN 'revoked_at' = ANY(:changed::text[]) THEN :revoked_at ELSE revoked_at END,
        scopes = CASE WHEN 'scopes' = ANY(:changed::text[]) THEN :scopes ELSE scopes END,
        token = CASE WHEN 'token' = ANY(:changed::text[]) THEN :token ELSE token END
      WHERE id = :id RETURNING id, created_at
    SQL
    Delete = exec 'DELETE FROM oauth_access_tokens WHERE id = :id'
    DeleteByApplicationId = exec 'DELETE FROM oauth_access_tokens WHERE application_id = :application_id'
    DeleteExpired = exec <<~SQL.squish
      DELETE FROM oauth_access_tokens WHERE id IN (
        SELECT id FROM oauth_access_tokens
        WHERE expires_in IS NOT NULL AND created_at + MAKE_INTERVAL(secs => expires_in) < :now
        ORDER BY id LIMIT :batch_size FOR UPDATE
      )
    SQL
    DeleteRevoked = exec <<~SQL.squish
      DELETE FROM oauth_access_tokens WHERE id IN (
        SELECT id FROM oauth_access_tokens WHERE revoked_at < :now ORDER BY id LIMIT :batch_size FOR UPDATE
      )
    SQL
    RevokeForOwner = many <<~SQL.squish
      UPDATE oauth_access_tokens SET revoked_at = :now WHERE id IN (
        SELECT id FROM oauth_access_tokens WHERE resource_owner_id = :resource_owner_id
          AND (:before_id::bigint IS NULL OR id < :before_id)
        ORDER BY id DESC LIMIT :batch_size FOR UPDATE
      ) RETURNING id
    SQL
    RevokeForApplicationOwner = exec 'UPDATE oauth_access_tokens SET revoked_at = :now WHERE application_id = :application_id AND resource_owner_id = :resource_owner_id AND revoked_at IS NULL'
    ClearLastUsedIp = exec <<~SQL.squish
      UPDATE oauth_access_tokens SET last_used_ip = NULL WHERE id IN (
        SELECT id FROM oauth_access_tokens WHERE last_used_at < :before AND last_used_ip IS NOT NULL
        ORDER BY id LIMIT :batch_size FOR UPDATE
      )
    SQL
  end

  module AccessGrantQueries
    extend Qsql::Queries

    Find = one 'SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g WHERE g.id = :id LIMIT 1'
    FindForUpdate = one 'SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g WHERE g.id = :id FOR UPDATE'
    FindByToken = one 'SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g WHERE g.token = :token LIMIT 1'
    LatestForOwner = one <<~SQL.squish
      SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g
      WHERE g.application_id = :application_id AND g.resource_owner_id = :resource_owner_id
      ORDER BY g.id DESC LIMIT 1
    SQL
    ExistsToken = value 'SELECT 1 AS one FROM oauth_access_grants WHERE token = :token /*except_id*/ LIMIT 1'
    ExistsToken.optional(:except_id, 'AND id <> :id')
    Insert = one <<~SQL.squish
      INSERT INTO oauth_access_grants (application_id, code_challenge, code_challenge_method, created_at, expires_in, redirect_uri, resource_owner_id, revoked_at, scopes, token)
      VALUES (:application_id, :code_challenge, :code_challenge_method, :created_at, :expires_in, :redirect_uri, :resource_owner_id, :revoked_at, :scopes, :token)
      RETURNING id, created_at
    SQL
    InsertWithId = one <<~SQL.squish
      INSERT INTO oauth_access_grants (id, application_id, code_challenge, code_challenge_method, created_at, expires_in, redirect_uri, resource_owner_id, revoked_at, scopes, token)
      VALUES (:id, :application_id, :code_challenge, :code_challenge_method, :created_at, :expires_in, :redirect_uri, :resource_owner_id, :revoked_at, :scopes, :token)
      RETURNING id, created_at
    SQL
    UpdateAll = one <<~SQL.squish
      UPDATE oauth_access_grants SET
        application_id = CASE WHEN 'application_id' = ANY(:changed::text[]) THEN :application_id ELSE application_id END,
        code_challenge = CASE WHEN 'code_challenge' = ANY(:changed::text[]) THEN :code_challenge ELSE code_challenge END,
        code_challenge_method = CASE WHEN 'code_challenge_method' = ANY(:changed::text[]) THEN :code_challenge_method ELSE code_challenge_method END,
        expires_in = CASE WHEN 'expires_in' = ANY(:changed::text[]) THEN :expires_in ELSE expires_in END,
        redirect_uri = CASE WHEN 'redirect_uri' = ANY(:changed::text[]) THEN :redirect_uri ELSE redirect_uri END,
        resource_owner_id = CASE WHEN 'resource_owner_id' = ANY(:changed::text[]) THEN :resource_owner_id ELSE resource_owner_id END,
        revoked_at = CASE WHEN 'revoked_at' = ANY(:changed::text[]) THEN :revoked_at ELSE revoked_at END,
        scopes = CASE WHEN 'scopes' = ANY(:changed::text[]) THEN :scopes ELSE scopes END,
        token = CASE WHEN 'token' = ANY(:changed::text[]) THEN :token ELSE token END
      WHERE id = :id RETURNING id, created_at
    SQL
    Delete = exec 'DELETE FROM oauth_access_grants WHERE id = :id'
    DeleteByApplicationId = exec 'DELETE FROM oauth_access_grants WHERE application_id = :application_id'
    DeleteExpired = exec <<~SQL.squish
      DELETE FROM oauth_access_grants WHERE id IN (
        SELECT id FROM oauth_access_grants
        WHERE expires_in IS NOT NULL AND created_at + MAKE_INTERVAL(secs => expires_in) < :now
        ORDER BY id LIMIT :batch_size
      )
    SQL
    DeleteRevoked = exec <<~SQL.squish
      DELETE FROM oauth_access_grants WHERE id IN (
        SELECT id FROM oauth_access_grants WHERE revoked_at < :now ORDER BY id LIMIT :batch_size
      )
    SQL
    RevokeForOwner = exec 'UPDATE oauth_access_grants SET revoked_at = :now WHERE resource_owner_id = :resource_owner_id'
    RevokeForApplicationOwner = exec 'UPDATE oauth_access_grants SET revoked_at = :now WHERE application_id = :application_id AND resource_owner_id = :resource_owner_id AND revoked_at IS NULL'
  end
end
