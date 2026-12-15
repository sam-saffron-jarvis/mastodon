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
  Collection = many <<~SQL.squish
    SELECT to_jsonb(k) AS attributes FROM keypairs k
    WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*account_id*/ /*account_ids*/ /*uri*/ /*uri_not*/ /*uris_not*/
      /*type*/ /*local_fragment*/ /*unexpired*/ /*usable*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND k.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND k.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:account_id, 'AND k.account_id = :account_id')
    .optional(:account_ids, 'AND k.account_id = ANY(:account_ids::bigint[])')
    .optional(:uri, 'AND k.uri = :uri')
    .optional(:uri_not, 'AND k.uri <> :uri')
    .optional(:uris_not, 'AND (k.uri IS NULL OR k.uri <> ALL(:uris::text[]))')
    .optional(:type, 'AND k.type = :type')
    .optional(:local_fragment, 'AND k.local_fragment = :local_fragment')
    .optional(:unexpired, 'AND (k.expires_at IS NULL OR k.expires_at > :now)')
    .optional(:usable, 'AND k.revoked = FALSE AND (k.expires_at IS NULL OR k.expires_at > :now)')
    .optional(:by_id_asc, order: 'ORDER BY k.id ASC')
    .optional(:by_id_desc, order: 'ORDER BY k.id DESC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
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
  DeleteByIds = exec 'DELETE FROM keypairs WHERE id = ANY(:ids::bigint[])'
  DeleteByAccountId = exec 'DELETE FROM keypairs WHERE account_id = :account_id'
end
