# frozen_string_literal: true

module WebPushSubscriptionQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, data, endpoint, key_auth, key_p256dh, standard,
    created_at, updated_at, access_token_id, user_id
  SQL

  Find = one 'SELECT {columns} FROM web_push_subscriptions WHERE id = :id LIMIT 1'

  FindOwnedById = one 'SELECT {columns} FROM web_push_subscriptions WHERE id = :id AND user_id = :user_id'

  FindByEndpoint = one 'SELECT {columns} FROM web_push_subscriptions WHERE endpoint = :endpoint LIMIT 1'

  Count = value 'SELECT COUNT(*) FROM web_push_subscriptions'

  Rows = many <<~SQL
    SELECT {columns} FROM web_push_subscriptions
    WHERE (:user_id::bigint IS NULL OR user_id = :user_id::bigint)
      AND (:access_token_id::bigint IS NULL OR access_token_id = :access_token_id::bigint)
      AND (cardinality(:access_token_ids::bigint[]) = 0 OR access_token_id = ANY(:access_token_ids::bigint[]))
      AND (:id::bigint IS NULL OR id = :id::bigint)
      AND (:endpoint::varchar IS NULL OR endpoint = :endpoint::varchar)
    ORDER BY id ASC
  SQL

  Insert = one <<~SQL
    INSERT INTO web_push_subscriptions
      (data, endpoint, key_auth, key_p256dh, standard, created_at, updated_at, access_token_id, user_id)
    VALUES
      (:data, :endpoint, :key_auth, :key_p256dh, :standard, :created_at, :updated_at, :access_token_id, :user_id)
    RETURNING {columns}
  SQL

  Update = one <<~SQL
    UPDATE web_push_subscriptions
    SET data = :data, endpoint = :endpoint, key_auth = :key_auth,
        key_p256dh = :key_p256dh, standard = :standard,
        access_token_id = :access_token_id, user_id = :user_id, updated_at = :updated_at
    WHERE id = :id
    RETURNING {columns}
  SQL

  Delete = exec 'DELETE FROM web_push_subscriptions WHERE id = :id'

  DeleteWhere = exec <<~SQL
    DELETE FROM web_push_subscriptions
    WHERE (:user_id::bigint IS NULL OR user_id = :user_id::bigint)
      AND (:access_token_id::bigint IS NULL OR access_token_id = :access_token_id::bigint)
      AND (cardinality(:access_token_ids::bigint[]) = 0 OR access_token_id = ANY(:access_token_ids::bigint[]))
      AND (:id::bigint IS NULL OR id = :id::bigint)
      AND (:endpoint::varchar IS NULL OR endpoint = :endpoint::varchar)
  SQL
end
