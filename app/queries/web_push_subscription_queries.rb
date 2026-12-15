# frozen_string_literal: true

module WebPushSubscriptionQueries
  extend Qsql::Queries

  fragment :columns, <<~SQL.squish
    id, data, endpoint, key_auth, key_p256dh, standard,
    created_at, updated_at, access_token_id, user_id
  SQL

  Find = one 'SELECT {columns} FROM web_push_subscriptions WHERE id = :id LIMIT 1'

  FindOwnedById = one 'SELECT {columns} FROM web_push_subscriptions WHERE id = :id AND user_id = :user_id'

  ForUser = many 'SELECT {columns} FROM web_push_subscriptions WHERE user_id = :user_id ORDER BY id'
  ForToken = many 'SELECT {columns} FROM web_push_subscriptions WHERE access_token_id = :token_id ORDER BY id'

  Count = value 'SELECT COUNT(*) FROM web_push_subscriptions'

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

  DeleteForTokens = exec 'DELETE FROM web_push_subscriptions WHERE access_token_id = ANY(:token_ids::bigint[])'

  # Match the app and its owner at deletion time. An empty set of matching
  # tokens must delete nothing, including when an app is revoked twice.
  DeleteForApplication = exec <<~SQL
    DELETE FROM web_push_subscriptions AS subscription
    USING oauth_access_tokens AS token
    WHERE subscription.access_token_id = token.id
      AND token.application_id = :application_id
      AND token.resource_owner_id = :owner_id
      AND token.revoked_at IS NULL
  SQL
end
