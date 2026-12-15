# frozen_string_literal: true

module WebauthnCredentialQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w WHERE w.id = :id LIMIT 1'
  AllRegistered = many 'SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w ORDER BY w.id'
  FirstById = one 'SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w ORDER BY w.id LIMIT 1'
  OwnedForAuthentication = one <<~SQL
    SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w WHERE w.user_id = :user_id AND w.external_id = :external_id
  SQL
  ForUser = many 'SELECT to_jsonb(w) AS attributes FROM webauthn_credentials w WHERE w.user_id = :user_id ORDER BY w.id'
  AllowedIdsForUser = many 'SELECT external_id FROM webauthn_credentials WHERE user_id = :user_id ORDER BY id'
  EnabledForUser = value 'SELECT 1 AS one FROM webauthn_credentials WHERE user_id = :user_id LIMIT 1'
  CountForUser = value 'SELECT count(*) AS count FROM webauthn_credentials WHERE user_id = :user_id'
  CountWithExternalId = value 'SELECT count(*) AS count FROM webauthn_credentials WHERE external_id = :external_id'
  ExistsExternalId = value 'SELECT 1 AS one FROM webauthn_credentials WHERE external_id = :external_id /*except_id*/ LIMIT 1'
  ExistsExternalId.optional(:except_id, 'AND id <> :id')
  ExistsNickname = value 'SELECT 1 AS one FROM webauthn_credentials WHERE nickname = :nickname AND user_id IS NOT DISTINCT FROM :user_id /*except_id*/ LIMIT 1'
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
  AdvanceVerifiedSignCount = one <<~SQL
    UPDATE webauthn_credentials SET sign_count = :new_count, updated_at = :used_at
    WHERE id = :id AND user_id = :user_id AND public_key = :verified_key
      AND sign_count = :verified_count AND (:new_count > sign_count OR (sign_count = 0 AND :new_count = 0))
    RETURNING sign_count, updated_at
  SQL
  UpdateAll = one <<~SQL
    UPDATE webauthn_credentials SET nickname = :nickname, public_key = :public_key, sign_count = :sign_count,
      updated_at = :updated_at, external_id = :external_id, user_id = :user_id
    WHERE id = :id RETURNING id, updated_at
  SQL
  Delete = one <<~SQL
    DELETE FROM webauthn_credentials w WHERE w.id = :id AND w.user_id IS NOT DISTINCT FROM :user_id::bigint
    RETURNING to_jsonb(w) AS attributes
  SQL
  DeleteByUser = exec 'DELETE FROM webauthn_credentials WHERE user_id = :user_id'
end
