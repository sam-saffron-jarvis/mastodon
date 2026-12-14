# frozen_string_literal: true

module IdentityQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(i) AS attributes FROM identities i WHERE i.id = :id LIMIT 1'
  FindByUidProvider = one 'SELECT to_jsonb(i) AS attributes FROM identities i WHERE i.uid = :uid AND i.provider = :provider LIMIT 1'
  ByUser = many 'SELECT to_jsonb(i) AS attributes FROM identities i WHERE i.user_id = :user_id ORDER BY i.id'
  ExistsUidProvider = value 'SELECT 1 AS one FROM identities WHERE uid = :uid AND provider = :provider /*except_id*/ LIMIT 1'
  ExistsUidProvider.optional(:except_id, 'AND id <> :id')
  Insert = one <<~SQL
    INSERT INTO identities (provider, uid, user_id, created_at, updated_at)
    VALUES (:provider, :uid, :user_id, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO identities (id, provider, uid, user_id, created_at, updated_at)
    VALUES (:id, :provider, :uid, :user_id, :created_at, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE identities SET provider = :provider, uid = :uid, user_id = :user_id, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM identities WHERE id = :id'
end

module LoginActivityQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(l) AS attributes FROM login_activities l WHERE l.id = :id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(l) AS attributes FROM login_activities l
    WHERE TRUE /*user_id*/ /*id*/ /*success*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:user_id, 'AND l.user_id = :user_id')
    .optional(:id, 'AND l.id = :id')
    .optional(:success, 'AND l.success = :success')
    .optional(:recent, order: 'ORDER BY l.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  Insert = one <<~SQL
    INSERT INTO login_activities (authentication_method, failure_reason, ip, provider, success, user_agent, created_at, user_id)
    VALUES (:authentication_method, :failure_reason, :ip, :provider, :success, :user_agent, :created_at, :user_id)
    RETURNING id, created_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO login_activities (id, authentication_method, failure_reason, ip, provider, success, user_agent, created_at, user_id)
    VALUES (:id, :authentication_method, :failure_reason, :ip, :provider, :success, :user_agent, :created_at, :user_id)
    RETURNING id, created_at
  SQL
  Delete = exec 'DELETE FROM login_activities WHERE id = :id'
  DeleteByUser = exec 'DELETE FROM login_activities WHERE user_id = :user_id'
end

module WebauthnCredentialQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w WHERE w.id = :id LIMIT 1'
  FindByExternalId = one 'SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w WHERE w.external_id = :external_id LIMIT 1'
  Collection = many <<~SQL
    SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w
    WHERE TRUE /*user_id*/ /*external_id*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:user_id, 'AND w.user_id = :user_id')
    .optional(:external_id, 'AND w.external_id = :external_id')
    .optional(:by_id, order: 'ORDER BY w.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  ExistsExternalId = value 'SELECT 1 AS one FROM webauthn_credentials WHERE external_id = :external_id /*except_id*/ LIMIT 1'
  ExistsExternalId.optional(:except_id, 'AND id <> :id')
  ExistsNickname = value 'SELECT 1 AS one FROM webauthn_credentials WHERE nickname = :nickname AND user_id = :user_id /*except_id*/ LIMIT 1'
  ExistsNickname.optional(:except_id, 'AND id <> :id')
  Insert = one <<~SQL
    INSERT INTO webauthn_credentials (nickname, public_key, sign_count, created_at, updated_at, external_id, user_id)
    VALUES (:nickname, :public_key, :sign_count, :created_at, :updated_at, :external_id, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO webauthn_credentials (id, nickname, public_key, sign_count, created_at, updated_at, external_id, user_id)
    VALUES (:id, :nickname, :public_key, :sign_count, :created_at, :updated_at, :external_id, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE webauthn_credentials SET nickname = :nickname, public_key = :public_key, sign_count = :sign_count,
      updated_at = :updated_at, external_id = :external_id, user_id = :user_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM webauthn_credentials WHERE id = :id'
  DeleteByUser = exec 'DELETE FROM webauthn_credentials WHERE user_id = :user_id'
end

module SessionActivationQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.id = :id LIMIT 1'
  FindBySessionId = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.session_id = :session_id LIMIT 1'
  ByUser = many 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.user_id = :user_id ORDER BY s.id DESC'
  ByUserExceptSession = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id <> :session_id ORDER BY s.id DESC
  SQL
  Exclusive = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id <> :session_id
  SQL
  Latest = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id ORDER BY s.id DESC LIMIT :limit OFFSET :offset
  SQL
  ExistsSession = value 'SELECT 1 AS one FROM session_activations WHERE session_id = :session_id LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO session_activations (ip, user_agent, created_at, updated_at, access_token_id, session_id, user_id, web_push_subscription_id)
    VALUES (:ip, :user_agent, :created_at, :updated_at, :access_token_id, :session_id, :user_id, :web_push_subscription_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO session_activations (id, ip, user_agent, created_at, updated_at, access_token_id, session_id, user_id, web_push_subscription_id)
    VALUES (:id, :ip, :user_agent, :created_at, :updated_at, :access_token_id, :session_id, :user_id, :web_push_subscription_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE session_activations SET ip = :ip::text::inet, user_agent = :user_agent, updated_at = :updated_at,
      access_token_id = :access_token_id, session_id = :session_id, user_id = :user_id,
      web_push_subscription_id = :web_push_subscription_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = exec 'DELETE FROM session_activations WHERE id = :id'
  DeleteByUser = exec 'DELETE FROM session_activations WHERE user_id = :user_id'
  DeleteBySessionId = exec 'DELETE FROM session_activations WHERE session_id = :session_id'
  DeleteByIds = exec 'DELETE FROM session_activations WHERE id = ANY(:ids::bigint[])'
end

module InviteQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(i) AS attributes FROM invites i WHERE i.id = :id LIMIT 1'
  FindByCode = one 'SELECT to_jsonb(i) AS attributes FROM invites i WHERE i.code = :code LIMIT 1'
  ByUser = many 'SELECT to_jsonb(i) AS attributes FROM invites i WHERE i.user_id = :user_id ORDER BY i.id'
  Collection = many <<~SQL
    SELECT to_jsonb(i) AS attributes FROM invites i
    WHERE TRUE /*ids*/ /*id*/ /*user_id*/ /*code*/ /*available*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND i.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND i.id = :id')
    .optional(:user_id, 'AND i.user_id = :user_id')
    .optional(:code, 'AND i.code = :code')
    .optional(:available, 'AND (i.expires_at IS NULL OR i.expires_at >= :now)')
    .optional(:recent, order: 'ORDER BY i.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  ExistsCode = value 'SELECT 1 AS one FROM invites WHERE code = :code LIMIT 1'
  Insert = one <<~SQL
    INSERT INTO invites (autofollow, code, comment, expires_at, max_uses, uses, created_at, updated_at, user_id)
    VALUES (:autofollow, :code, :comment, :expires_at, :max_uses, :uses, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL
    INSERT INTO invites (id, autofollow, code, comment, expires_at, max_uses, uses, created_at, updated_at, user_id)
    VALUES (:id, :autofollow, :code, :comment, :expires_at, :max_uses, :uses, :created_at, :updated_at, :user_id)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE invites SET autofollow = :autofollow, code = :code, comment = :comment, expires_at = :expires_at,
      max_uses = :max_uses, uses = :uses, updated_at = :updated_at, user_id = :user_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  IncrementUses = value 'UPDATE invites SET uses = uses + 1 WHERE id = :id RETURNING uses'
  Delete = exec 'DELETE FROM invites WHERE id = :id'
end
