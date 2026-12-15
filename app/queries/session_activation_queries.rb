module SessionActivationQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.id = :id LIMIT 1'
  FindBySessionId = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.session_id = :session_id LIMIT 1'
  FindByWebPushSubscriptionId = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.web_push_subscription_id = :web_push_subscription_id LIMIT 1'
  FindOwnedBySessionId = one <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id = :session_id
  SQL
  RecentForUser = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id ORDER BY s.updated_at DESC, s.id DESC
  SQL
  ExistsSession = value 'SELECT 1 AS one FROM session_activations WHERE session_id = :session_id LIMIT 1'
  ExistsOwnedSession = value 'SELECT 1 AS one FROM session_activations WHERE session_id = :session_id AND user_id = :user_id LIMIT 1'

  RevocationByCookie = many 'SELECT id, user_id FROM session_activations WHERE session_id = :session_id'
  OwnedRevocationById = many 'SELECT id, user_id FROM session_activations WHERE id = :id AND user_id = :user_id'
  AllUserRevocations = many 'SELECT id, user_id FROM session_activations WHERE user_id = :user_id'
  OtherUserRevocations = many <<~SQL
    SELECT id, user_id FROM session_activations WHERE user_id = :user_id AND session_id <> :session_id
  SQL
  AllOtherRevocations = many 'SELECT id, user_id FROM session_activations WHERE session_id <> :session_id'
  BeyondUserLimit = many <<~SQL
    SELECT id, user_id FROM session_activations WHERE user_id = :user_id ORDER BY id DESC OFFSET :keep
  SQL
  BeyondGlobalLimit = many 'SELECT id, user_id FROM session_activations ORDER BY id DESC OFFSET :keep'
  ExpiredBatch = many <<~SQL
    SELECT id, user_id FROM session_activations WHERE updated_at < :cutoff AND id <= :max_id ORDER BY id DESC LIMIT 1000
  SQL
  IpErasureBatch = many <<~SQL
    SELECT id FROM session_activations WHERE updated_at < :cutoff AND ip IS NOT NULL AND id <= :max_id
    ORDER BY id DESC LIMIT 1000
  SQL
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
  RecordActivity = one <<~SQL
    UPDATE session_activations
    SET ip = CASE WHEN :replace_ip::boolean THEN :ip::inet ELSE ip END,
        updated_at = GREATEST(updated_at, :observed_at::timestamp)
    WHERE id = :id AND user_id = :user_id
    RETURNING to_jsonb(ip) AS ip, updated_at
  SQL
  LockForPushReplacement = one <<~SQL
    SELECT id, user_id, access_token_id, web_push_subscription_id
    FROM session_activations WHERE id = :id AND user_id = :user_id FOR NO KEY UPDATE
  SQL
  SetPushSubscription = one <<~SQL
    UPDATE session_activations
    SET web_push_subscription_id = :subscription_id, updated_at = GREATEST(updated_at, :attached_at::timestamp)
    WHERE id = :id AND user_id = :user_id AND access_token_id = :access_token_id
    RETURNING updated_at
  SQL
  Count = value 'SELECT count(*) AS count FROM session_activations'
  DestroySelected = many <<~SQL
    DELETE FROM session_activations s
    USING unnest(:ids::bigint[], :user_ids::bigint[]) selected(id, user_id)
    WHERE s.id = selected.id AND s.user_id = selected.user_id AND (:inactive_before::timestamp IS NULL OR s.updated_at < :inactive_before::timestamp)
    RETURNING s.id, s.user_id, s.access_token_id, s.web_push_subscription_id
  SQL
  DestroyOwnedToken = value <<~SQL
    DELETE FROM oauth_access_tokens WHERE id = :token_id AND resource_owner_id = :user_id
    RETURNING id
  SQL
  DestroyOwnedSubscription = exec <<~SQL
    DELETE FROM web_push_subscriptions WHERE id = :subscription_id AND user_id = :user_id
  SQL
  Delete = exec 'DELETE FROM session_activations WHERE id = :id'
  DeleteByUser = exec 'DELETE FROM session_activations WHERE user_id = :user_id'
  DeleteBySessionId = exec 'DELETE FROM session_activations WHERE session_id = :session_id'
  DeleteByIds = exec 'DELETE FROM session_activations WHERE id = ANY(:ids::bigint[])'
  UpdateIpNullByIds = exec <<~SQL
    UPDATE session_activations SET ip = NULL WHERE id = ANY(:ids::bigint[]) AND updated_at < :cutoff
  SQL
end
