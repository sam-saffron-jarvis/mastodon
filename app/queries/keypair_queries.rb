# frozen_string_literal: true

module KeypairQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(k) AS attributes FROM keypairs k WHERE k.id = :id LIMIT 1'
  FindByUri = one 'SELECT to_jsonb(k) AS attributes FROM keypairs k WHERE k.uri = :uri LIMIT 1'
  FindOwnedByUri = one <<~SQL
    SELECT to_jsonb(k) AS attributes FROM keypairs k WHERE k.account_id = :account_id AND k.uri = :uri LIMIT 1
  SQL
  FirstForAccount = one <<~SQL
    SELECT to_jsonb(k) AS attributes FROM keypairs k WHERE k.account_id = :account_id ORDER BY k.id LIMIT 1
  SQL
  FirstUsableForAccount = one <<~SQL
    SELECT to_jsonb(k) AS attributes FROM keypairs k
    WHERE k.account_id = :account_id AND k.revoked = FALSE AND (k.expires_at IS NULL OR k.expires_at > :now)
      AND (:type::integer IS NULL OR k.type = :type::integer)
    ORDER BY k.id LIMIT 1
  SQL
  ForAccount = many 'SELECT to_jsonb(k) AS attributes FROM keypairs k WHERE k.account_id = :account_id'
  ExistsForAccount = value 'SELECT 1 AS one FROM keypairs WHERE account_id = :account_id LIMIT 1'
  PublicKeysForAccount = column 'SELECT public_key FROM keypairs WHERE account_id = :account_id'
  UnpublishedIds = column <<~SQL
    SELECT id FROM keypairs
    WHERE account_id = :account_id AND (uri IS NULL OR uri <> ALL(:published_uris::text[]))
  SQL
  Count = value 'SELECT count(*) FROM keypairs k'
  ExistsUri = value 'SELECT 1 AS one FROM keypairs WHERE uri = :uri /*except_id*/ LIMIT 1'
  ExistsUri.optional(:except_id, 'AND id <> :id')
  ExistsLocalFragment = value 'SELECT 1 AS one FROM keypairs WHERE account_id = :account_id AND local_fragment = :local_fragment /*except_id*/ LIMIT 1'
  ExistsLocalFragment.optional(:except_id, 'AND id <> :id')
  Insert = one <<~SQL.squish
    INSERT INTO keypairs (account_id, created_at, expires_at, local_fragment, private_key, public_key, revoked, type, uri, updated_at)
    VALUES (:account_id, :created_at, :expires_at, :local_fragment, :private_key_ciphertext, :public_key, :revoked, :type, :uri, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  InsertWithId = one <<~SQL.squish
    INSERT INTO keypairs (id, account_id, created_at, expires_at, local_fragment, private_key, public_key, revoked, type, uri, updated_at)
    VALUES (:id, :account_id, :created_at, :expires_at, :local_fragment, :private_key_ciphertext, :public_key, :revoked, :type, :uri, :updated_at)
    RETURNING id, created_at, updated_at
  SQL
  UpdateAll = one <<~SQL.squish
    UPDATE keypairs SET account_id = :account_id, expires_at = :expires_at, local_fragment = :local_fragment,
      private_key = :private_key_ciphertext, public_key = :public_key, revoked = :revoked, type = :type,
      uri = :uri, updated_at = :updated_at
    WHERE id = :id RETURNING id, updated_at
  SQL
  UpsertRemote = one <<~SQL.squish
    INSERT INTO keypairs (account_id, created_at, expires_at, local_fragment, private_key, public_key, revoked, type, uri, updated_at)
    VALUES (:account_id, :created_at, :expires_at, :local_fragment, :private_key_ciphertext, :public_key, :revoked, :type, :uri, :updated_at)
    ON CONFLICT (uri) DO UPDATE SET
      account_id = EXCLUDED.account_id, public_key = EXCLUDED.public_key, type = EXCLUDED.type,
      expires_at = EXCLUDED.expires_at, revoked = EXCLUDED.revoked, updated_at = EXCLUDED.updated_at
    RETURNING id, created_at, updated_at
  SQL
  Delete = exec 'DELETE FROM keypairs WHERE id = :id'
  DeleteByIds = exec 'DELETE FROM keypairs WHERE account_id = :account_id AND id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM keypairs WHERE account_id = :account_id'
end
