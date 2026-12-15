module SessionActivationQueries
  extend Qsql::Queries

  Find = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.id = :id LIMIT 1'
  FindBySessionId = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.session_id = :session_id LIMIT 1'
  FindByWebPushSubscriptionId = one 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.web_push_subscription_id = :web_push_subscription_id LIMIT 1'
  ByUser = many 'SELECT to_jsonb(s) AS attributes FROM session_activations s WHERE s.user_id = :user_id ORDER BY s.id DESC'
  Collection = many <<~SQL.squish
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE TRUE /*ids*/ /*id*/ /*id_null*/ /*user_id*/ /*session_id*/ /*web_push_subscription_id*/
      /*updated_before*/ /*updated_after*/ /*order*/ /*limit*/ /*offset*/
  SQL
  Collection.optional(:ids, 'AND s.id = ANY(:ids::bigint[])')
    .optional(:id, 'AND s.id = :id')
    .optional(:id_null, 'AND FALSE')
    .optional(:user_id, 'AND s.user_id = :user_id')
    .optional(:session_id, 'AND s.session_id = :session_id')
    .optional(:web_push_subscription_id, 'AND s.web_push_subscription_id = :web_push_subscription_id')
    .optional(:updated_before, 'AND s.updated_at < :before_cutoff')
    .optional(:updated_after, 'AND s.updated_at >= :after_cutoff')
    .optional(:by_updated_at_desc, order: 'ORDER BY s.updated_at DESC, s.id DESC')
    .optional(:by_updated_at_asc, order: 'ORDER BY s.updated_at ASC, s.id ASC')
    .optional(:by_id_desc, order: 'ORDER BY s.id DESC')
    .optional(:by_id_asc, order: 'ORDER BY s.id ASC')
    .optional(:limit, 'LIMIT :limit')
    .optional(:offset, 'OFFSET :offset')
  ByUserExceptSession = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id <> :session_id ORDER BY s.id DESC
  SQL
  Exclusive = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id AND s.session_id <> :session_id
  SQL
  ExclusiveAll = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.session_id <> :session_id
  SQL
  Latest = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    WHERE s.user_id = :user_id ORDER BY s.id DESC LIMIT :limit OFFSET :offset
  SQL
  LatestGlobal = many <<~SQL
    SELECT to_jsonb(s) AS attributes FROM session_activations s
    ORDER BY s.id DESC LIMIT :limit OFFSET :offset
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
  Count = value 'SELECT count(*) AS count FROM session_activations'
  DestroySelected = many <<~SQL
    DELETE FROM session_activations s
    USING unnest(:ids::bigint[], :user_ids::bigint[]) selected(id, user_id)
    WHERE s.id = selected.id AND s.user_id = selected.user_id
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
  UpdateIpNullByIds = exec 'UPDATE session_activations SET ip = NULL WHERE id = ANY(:ids::bigint[])'
end
