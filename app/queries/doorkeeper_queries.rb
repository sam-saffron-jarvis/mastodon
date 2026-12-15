# frozen_string_literal: true

# Explicit SQL surface for Doorkeeper's OAuth tables. The three Doorkeeper
# models are plain ActiveModel value objects backed by these named statements;
# no ActiveRecord relation or dynamic SQL builder is involved.
module DoorkeeperQueries
  module ApplicationQueries
    extend Qsql::Queries

    Find = one 'SELECT to_jsonb(a) AS attributes FROM oauth_applications a WHERE a.id = :id LIMIT 1'
    FindByUid = one 'SELECT to_jsonb(a) AS attributes FROM oauth_applications a WHERE a.uid = :uid LIMIT 1'
    Collection = many <<~SQL.squish
      SELECT to_jsonb(a) AS attributes FROM oauth_applications a
      WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*uid*/ /*name*/ /*owner_id*/ /*owner_type*/
        /*superapp*/ /*not_superapp*/ /*confidential*/ /*not_confidential*/ /*secret*/
        /*order*/ /*limit*/ /*offset*/
    SQL
    Collection.optional(:ids, 'AND a.id = ANY(:ids::bigint[])')
      .optional(:id, 'AND a.id = :id')
      .optional(:id_null, 'AND FALSE')
      .optional(:uid, 'AND a.uid = :uid')
      .optional(:name, 'AND a.name = :name')
      .optional(:owner_id, 'AND a.owner_id = :owner_id')
      .optional(:owner_type, 'AND a.owner_type = :owner_type')
      .optional(:superapp, 'AND a.superapp = TRUE')
      .optional(:not_superapp, 'AND a.superapp = FALSE')
      .optional(:confidential, 'AND a.confidential = TRUE')
      .optional(:not_confidential, 'AND a.confidential = FALSE')
      .optional(:secret, 'AND a.secret = :secret')
      .optional(:by_id_desc, order: 'ORDER BY a.id DESC')
      .optional(:by_id_asc, order: 'ORDER BY a.id ASC')
      .optional(:by_created_at_desc, order: 'ORDER BY a.created_at DESC, a.id DESC')
      .optional(:by_created_at_asc, order: 'ORDER BY a.created_at ASC, a.id ASC')
      .optional(:limit, 'LIMIT :limit')
      .optional(:offset, 'OFFSET :offset')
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
      UPDATE oauth_applications SET confidential = :confidential, name = :name, owner_id = :owner_id,
        owner_type = :owner_type, redirect_uri = :redirect_uri, scopes = :scopes, secret = :secret,
        superapp = :superapp, uid = :uid, updated_at = :updated_at, website = :website
      WHERE id = :id RETURNING id, updated_at
    SQL
    UpdateNameByIds = exec 'UPDATE oauth_applications SET name = :name WHERE id = ANY(:ids::bigint[])'
    Delete = exec 'DELETE FROM oauth_applications WHERE id = :id'
    DeleteByIds = exec 'DELETE FROM oauth_applications WHERE id = ANY(:ids::bigint[])'
  end

  module AccessTokenQueries
    extend Qsql::Queries

    Find = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.id = :id LIMIT 1'
    FindForUpdate = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.id = :id FOR UPDATE'
    FindByToken = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.token = :token LIMIT 1'
    FindByRefreshToken = one 'SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t WHERE t.refresh_token = :refresh_token LIMIT 1'
    FindByApplicationForUpdate = one <<~SQL.squish
      SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t
      WHERE t.application_id = :application_id AND t.resource_owner_id = :resource_owner_id
      ORDER BY t.id ASC LIMIT 1 FOR UPDATE
    SQL
    Collection = many <<~SQL.squish
      SELECT to_jsonb(t) AS attributes FROM oauth_access_tokens t
      WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*except_ids*/ /*token*/ /*refresh_token*/
        /*application_id*/ /*application_id_null*/ /*application_ids*/ /*resource_owner_id*/ /*resource_owner_id_null*/ /*resource_owner_ids*/
        /*revoked_null*/ /*revoked_present*/ /*revoked*/ /*expired*/ /*not_expired*/
        /*last_used_before*/ /*last_used_after*/ /*last_used_null*/ /*last_used_present*/
        /*order*/ /*limit*/ /*offset*/
    SQL
    Collection.optional(:ids, 'AND t.id = ANY(:ids::bigint[])')
      .optional(:except_ids, 'AND t.id <> ALL(:except_ids::bigint[])')
      .optional(:id, 'AND t.id = :id')
      .optional(:id_null, 'AND FALSE')
      .optional(:token, 'AND t.token = :token')
      .optional(:refresh_token, 'AND t.refresh_token = :refresh_token')
      .optional(:application_id, 'AND t.application_id = :application_id')
      .optional(:application_id_null, 'AND t.application_id IS NULL')
      .optional(:application_ids, 'AND t.application_id = ANY(:application_ids::bigint[])')
      .optional(:resource_owner_id, 'AND t.resource_owner_id = :resource_owner_id')
      .optional(:resource_owner_id_null, 'AND t.resource_owner_id IS NULL')
      .optional(:resource_owner_ids, 'AND t.resource_owner_id = ANY(:resource_owner_ids::bigint[])')
      .optional(:revoked_null, 'AND t.revoked_at IS NULL')
      .optional(:revoked_present, 'AND t.revoked_at IS NOT NULL')
      .optional(:revoked, 'AND t.revoked_at IS NOT NULL AND t.revoked_at < :now')
      .optional(:expired, 'AND t.expires_in IS NOT NULL AND t.created_at + MAKE_INTERVAL(secs => t.expires_in) < :now')
      .optional(:not_expired, <<~SQL.squish)
        AND t.revoked_at IS NULL AND (t.expires_in IS NULL OR t.created_at + MAKE_INTERVAL(secs => t.expires_in) >= :now)
      SQL
      .optional(:last_used_before, 'AND t.last_used_at IS NOT NULL AND t.last_used_at < :cutoff')
      .optional(:last_used_after, 'AND t.last_used_at IS NOT NULL AND t.last_used_at >= :cutoff')
      .optional(:last_used_null, 'AND t.last_used_at IS NULL')
      .optional(:last_used_present, 'AND t.last_used_at IS NOT NULL')
      .optional(:by_id_asc, order: 'ORDER BY t.id ASC')
      .optional(:by_id_desc, order: 'ORDER BY t.id DESC')
      .optional(:by_created_at_asc, order: 'ORDER BY t.created_at ASC, t.id ASC')
      .optional(:by_created_at_desc, order: 'ORDER BY t.created_at DESC, t.id DESC')
      .optional(:limit, 'LIMIT :limit')
      .optional(:offset, 'OFFSET :offset')
    CountAll = value 'SELECT COUNT(*) AS count FROM oauth_access_tokens t'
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
    DeleteByIds = exec 'DELETE FROM oauth_access_tokens WHERE id = ANY(:ids::bigint[])'
    DeleteByApplicationId = exec 'DELETE FROM oauth_access_tokens WHERE application_id = :application_id'
    DeleteExpired = exec <<~SQL.squish
      DELETE FROM oauth_access_tokens
      WHERE expires_in IS NOT NULL AND created_at + MAKE_INTERVAL(secs => expires_in) < :now
    SQL
    DeleteRevoked = exec <<~SQL.squish
      DELETE FROM oauth_access_tokens WHERE revoked_at IS NOT NULL AND revoked_at < :now
    SQL
    TouchRevokedByIds = exec 'UPDATE oauth_access_tokens SET revoked_at = :now WHERE id = ANY(:ids::bigint[])'
    RevokeForOwner = exec 'UPDATE oauth_access_tokens SET revoked_at = :now WHERE resource_owner_id = :resource_owner_id AND revoked_at IS NULL'
    RevokeForApplicationOwner = exec 'UPDATE oauth_access_tokens SET revoked_at = :now WHERE application_id = :application_id AND resource_owner_id = :resource_owner_id AND revoked_at IS NULL'
    RevokeForApplication = exec 'UPDATE oauth_access_tokens SET revoked_at = :now WHERE application_id = :application_id AND revoked_at IS NULL'
    ClearLastUsedIp = exec 'UPDATE oauth_access_tokens SET last_used_ip = NULL WHERE id = ANY(:ids::bigint[])'
  end

  module AccessGrantQueries
    extend Qsql::Queries

    Find = one 'SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g WHERE g.id = :id LIMIT 1'
    FindForUpdate = one 'SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g WHERE g.id = :id FOR UPDATE'
    FindByToken = one 'SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g WHERE g.token = :token LIMIT 1'
    Collection = many <<~SQL.squish
      SELECT to_jsonb(g) AS attributes FROM oauth_access_grants g
      WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*token*/ /*application_id*/ /*application_id_null*/
        /*resource_owner_id*/ /*resource_owner_id_null*/ /*resource_owner_ids*/
        /*revoked_null*/ /*revoked_present*/ /*revoked*/ /*expired*/ /*order*/ /*limit*/ /*offset*/
    SQL
    Collection.optional(:ids, 'AND g.id = ANY(:ids::bigint[])')
      .optional(:id, 'AND g.id = :id')
      .optional(:id_null, 'AND FALSE')
      .optional(:token, 'AND g.token = :token')
      .optional(:application_id, 'AND g.application_id = :application_id')
      .optional(:application_id_null, 'AND g.application_id IS NULL')
      .optional(:resource_owner_id, 'AND g.resource_owner_id = :resource_owner_id')
      .optional(:resource_owner_id_null, 'AND g.resource_owner_id IS NULL')
      .optional(:resource_owner_ids, 'AND g.resource_owner_id = ANY(:resource_owner_ids::bigint[])')
      .optional(:revoked_null, 'AND g.revoked_at IS NULL')
      .optional(:revoked_present, 'AND g.revoked_at IS NOT NULL')
      .optional(:revoked, 'AND g.revoked_at IS NOT NULL AND g.revoked_at < :now')
      .optional(:expired, 'AND g.expires_in IS NOT NULL AND g.created_at + MAKE_INTERVAL(secs => g.expires_in) < :now')
      .optional(:by_id_asc, order: 'ORDER BY g.id ASC')
      .optional(:by_id_desc, order: 'ORDER BY g.id DESC')
      .optional(:by_created_at_asc, order: 'ORDER BY g.created_at ASC, g.id ASC')
      .optional(:by_created_at_desc, order: 'ORDER BY g.created_at DESC, g.id DESC')
      .optional(:limit, 'LIMIT :limit')
      .optional(:offset, 'OFFSET :offset')
    CountAll = value 'SELECT COUNT(*) AS count FROM oauth_access_grants g'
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
      UPDATE oauth_access_grants SET application_id = :application_id, code_challenge = :code_challenge,
        code_challenge_method = :code_challenge_method, expires_in = :expires_in, redirect_uri = :redirect_uri,
        resource_owner_id = :resource_owner_id, revoked_at = :revoked_at, scopes = :scopes, token = :token
      WHERE id = :id RETURNING id, created_at
    SQL
    Delete = exec 'DELETE FROM oauth_access_grants WHERE id = :id'
    DeleteByIds = exec 'DELETE FROM oauth_access_grants WHERE id = ANY(:ids::bigint[])'
    DeleteByApplicationId = exec 'DELETE FROM oauth_access_grants WHERE application_id = :application_id'
    DeleteExpired = exec <<~SQL.squish
      DELETE FROM oauth_access_grants
      WHERE expires_in IS NOT NULL AND created_at + MAKE_INTERVAL(secs => expires_in) < :now
    SQL
    DeleteRevoked = exec <<~SQL.squish
      DELETE FROM oauth_access_grants WHERE revoked_at IS NOT NULL AND revoked_at < :now
    SQL
    TouchRevokedByIds = exec 'UPDATE oauth_access_grants SET revoked_at = :now WHERE id = ANY(:ids::bigint[])'
    RevokeForOwner = exec 'UPDATE oauth_access_grants SET revoked_at = :now WHERE resource_owner_id = :resource_owner_id AND revoked_at IS NULL'
    RevokeForApplicationOwner = exec 'UPDATE oauth_access_grants SET revoked_at = :now WHERE application_id = :application_id AND resource_owner_id = :resource_owner_id AND revoked_at IS NULL'
    RevokeForApplication = exec 'UPDATE oauth_access_grants SET revoked_at = :now WHERE application_id = :application_id AND revoked_at IS NULL'
  end
end
